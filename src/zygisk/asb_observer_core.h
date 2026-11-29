#ifndef ASB_OBSERVER_CORE_H
#define ASB_OBSERVER_CORE_H

#include "asb_observer_protocol.h"
#include <array>
#include <deque>
#include <map>

/* Bounded, event-driven aggregation. There is deliberately no timer or poll loop. */
enum class AsbObserverResult { accepted, duplicate, rate_limited, capacity, invalid };

class AsbObserverCore {
public:
    struct Process { std::string package; uint64_t start_ticks; int64_t started_ms; };

    /* fix277: burst_off is the most screen-off starts seen inside any 5-minute window. A user
     * rarely opens an app with the screen off, so a high value there points to a restart loop
     * or a wake storm - the energy case a whole-boot total hides. The window is a fixed ring
     * (32 x 8 bytes per package, 128 packages at most), not a growing container. */
    struct LedgerEntry {
        uint64_t screen_off = 0, screen_on = 0, top_app = 0;
        int64_t last_ms = 0;
        uint32_t burst_off = 0;
        uint32_t off_head = 0, off_count = 0;
        std::array<int64_t, ASB_OBSERVER_BURST_KEEP> off_ring{};
    };

    AsbObserverResult start(const AsbObserverFrame &frame, int64_t now_ms) {
        /* fix339: an allowlisted app's SPAWN frame starts the record too; the companion then
         * watches the exit through a process fd instead of relying on the app keeping a socket. */
        const bool observe_spawn = frame.kind == ASB_OBSERVER_EVENT_SPAWN && (frame.flags & ASB_OBSERVER_FLAG_OBSERVE);
        const int reason = asb_observer_frame_reason(frame);
        if (reason >= 0 || (frame.kind != ASB_OBSERVER_EVENT_PROCESS_START && !observe_spawn)) {
            reject_invalid(reason >= 0 ? static_cast<unsigned>(reason) : ASB_REJECT_FRAME_KIND);
            return AsbObserverResult::invalid;
        }
        if (processes_.count(frame.pid)) { ++duplicate_; ++dropped_; return AsbObserverResult::duplicate; }
        auto &history = history_[frame.package];
        while (!history.empty() && now_ms - history.front() >= 60000) history.pop_front();
        /* V66 dev16: an app often starts its main process and a sibling (":push", ":remote")
         * within the same second. The old rule kept one start per package per second, so the
         * sibling was dropped as rate-limited (15 of 144 events in an OP15 capture). A
         * different PID is a different process: up to three starts per second are taken, and
         * the per-minute cap still bounds a restart storm. */
        size_t last_second = 0;
        for (auto t = history.rbegin(); t != history.rend() && now_ms - *t < 1000; ++t) ++last_second;
        if (last_second >= ASB_OBSERVER_STARTS_PER_SECOND ||
            history.size() >= ASB_OBSERVER_MAX_EVENTS_PER_MINUTE) {
            ++rate_limited_; ++dropped_; return AsbObserverResult::rate_limited;
        }
        if (processes_.size() >= ASB_OBSERVER_MAX_PROCESSES) {
            ++capacity_dropped_; ++dropped_; return AsbObserverResult::capacity;
        }
        history.push_back(now_ms);
        processes_[frame.pid] = {frame.package, frame.process_start_ticks, frame.monotonic_ms};
        ++events_total_;
        return AsbObserverResult::accepted;
    }

    /* One rejected input, one primary reason: the reasons always sum to invalid(). */
    void reject_invalid(unsigned reason) {
        ++invalid_; ++dropped_;
        ++rejects_[reason < ASB_REJECT_COUNT ? reason : static_cast<unsigned>(ASB_REJECT_FRAME_KIND)];
    }
    uint64_t rejected(unsigned reason) const { return reason < ASB_REJECT_COUNT ? rejects_[reason] : 0; }

    bool exit(int pid) {
        auto it = processes_.find(pid);
        if (it == processes_.end()) return false;
        processes_.erase(it);
        ++events_total_;
        return true;
    }

    /* fix339: an exit seen twice (socket EOF and process fd) or for a reused PID counts once,
     * and only for the process instance that was started. */
    bool exit_if(int pid, uint64_t start_ticks) {
        auto it = processes_.find(pid);
        if (it == processes_.end() || it->second.start_ticks != start_ticks) return false;
        processes_.erase(it);
        ++events_total_;
        return true;
    }

    bool has(int pid, uint64_t start_ticks) const {
        auto it = processes_.find(pid);
        return it != processes_.end() && it->second.start_ticks == start_ticks;
    }

    /* A lifecycle hint is a request for fresh governor evidence, never a policy decision.
     * One global budget covers concurrent companion handlers and both ABIs in a process.
     * The screen-on check and final veto remain with the governor. */
    bool hint_permit(int64_t now_ms) {
        if (now_ms <= 0) return false;
        if (last_hint_ms_ >= 0 && now_ms < last_hint_ms_) {
            hint_history_.clear();
            last_hint_ms_ = -1;
        }
        if (last_hint_ms_ >= 0 && now_ms - last_hint_ms_ < ASB_OBSERVER_HINT_MIN_INTERVAL_MS)
            return false;
        while (!hint_history_.empty() && now_ms - hint_history_.front() >= 60000)
            hint_history_.pop_front();
        if (hint_history_.size() >= ASB_OBSERVER_HINT_MAX_PER_MINUTE) return false;
        hint_history_.push_back(now_ms);
        last_hint_ms_ = now_ms;
        return true;
    }

    /* fix272: a new top-app process is a cold start. Its own budget, separate from the
     * refresh hints: one per second at most and 20 per minute, shared by both ABIs. */
    bool launch_permit(int64_t now_ms) {
        if (now_ms <= 0) return false;
        if (last_launch_ms_ >= 0 && now_ms < last_launch_ms_) {
            launch_history_.clear();
            last_launch_ms_ = -1;
        }
        if (last_launch_ms_ >= 0 && now_ms - last_launch_ms_ < ASB_OBSERVER_LAUNCH_MIN_INTERVAL_MS)
            return false;
        while (!launch_history_.empty() && now_ms - launch_history_.front() >= 60000)
            launch_history_.pop_front();
        if (launch_history_.size() >= ASB_OBSERVER_LAUNCH_MAX_PER_MINUTE) return false;
        launch_history_.push_back(now_ms);
        last_launch_ms_ = now_ms;
        return true;
    }

    /* fix272: process starts per package for this boot, split by the screen state the
     * governor last published. Bounded: a full table drops the entry seen least and longest
     * ago, so a burst of one-off packages cannot grow it. */
    void ledger_record(const std::string &package, int screen_on, bool top_app, int64_t now_ms) {
        auto it = ledger_.find(package);
        if (it == ledger_.end()) {
            if (ledger_.size() >= ASB_OBSERVER_LEDGER_MAX) {
                auto victim = ledger_.begin();
                for (auto c = ledger_.begin(); c != ledger_.end(); ++c) {
                    const uint64_t a = c->second.screen_off + c->second.screen_on;
                    const uint64_t b = victim->second.screen_off + victim->second.screen_on;
                    if (a < b || (a == b && c->second.last_ms < victim->second.last_ms)) victim = c;
                }
                ledger_.erase(victim);
                ++ledger_evicted_;
            }
            it = ledger_.emplace(package, LedgerEntry()).first;
        }
        if (screen_on == 0) {
            LedgerEntry &e = it->second;
            ++e.screen_off;
            e.off_ring[e.off_head] = now_ms;
            e.off_head = (e.off_head + 1u) % ASB_OBSERVER_BURST_KEEP;
            if (e.off_count < ASB_OBSERVER_BURST_KEEP) ++e.off_count;
            uint32_t recent = 0;
            for (uint32_t i = 0; i < e.off_count; ++i) {
                const uint32_t at = (e.off_head + ASB_OBSERVER_BURST_KEEP - 1u - i) % ASB_OBSERVER_BURST_KEEP;
                if (now_ms - e.off_ring[at] >= ASB_OBSERVER_BURST_WINDOW_MS) break;
                ++recent;
            }
            if (recent > e.burst_off) e.burst_off = recent;
        } else {
            ++it->second.screen_on;
        }
        if (top_app) ++it->second.top_app;
        it->second.last_ms = now_ms;
        ++ledger_events_;
    }

    /* TTL applies to rate-window history, never to a live process with no events. */
    void prune(int64_t now_ms) {
        for (auto it = history_.begin(); it != history_.end();) {
            auto &q = it->second;
            while (!q.empty() && now_ms - q.front() >= 60000) q.pop_front();
            if (q.empty()) it = history_.erase(it); else ++it;
        }
    }

    size_t loaded() const { return processes_.size(); }
    uint64_t events_total() const { return events_total_; }
    uint64_t dropped() const { return dropped_; }
    uint64_t rate_limited() const { return rate_limited_; }
    uint64_t duplicate() const { return duplicate_; }
    uint64_t invalid() const { return invalid_; }
    uint64_t capacity_dropped() const { return capacity_dropped_; }
    const std::map<int, Process> &processes() const { return processes_; }
    const std::map<std::string, LedgerEntry> &ledger() const { return ledger_; }
    uint64_t ledger_events() const { return ledger_events_; }
    uint64_t ledger_evicted() const { return ledger_evicted_; }

private:
    std::map<int, Process> processes_;
    std::map<std::string, std::deque<int64_t>> history_;
    std::deque<int64_t> hint_history_;
    int64_t last_hint_ms_ = -1;
    std::deque<int64_t> launch_history_;
    int64_t last_launch_ms_ = -1;
    std::map<std::string, LedgerEntry> ledger_;
    uint64_t ledger_events_ = 0, ledger_evicted_ = 0;
    uint64_t events_total_ = 0, dropped_ = 0, rate_limited_ = 0;
    uint64_t duplicate_ = 0, invalid_ = 0, capacity_dropped_ = 0;
    std::array<uint64_t, ASB_REJECT_COUNT> rejects_{};
};

#endif
