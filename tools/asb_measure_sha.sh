#!/bin/sh
# Evolution plan E13: the hash of the code that measures (the lab's blocks between its
# ASB_MEASURE_BEGIN/END marks and the energy scale). runtime/asb_measure.gen carries it with the
# measurement version; tests/asb_smart.sh fails when they disagree.
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
{ sed -n '/ASB_MEASURE_BEGIN/,/ASB_MEASURE_END/p' "$ROOT/src/asb_lab.h"; cat "$ROOT/src/asb_energy.h"; } | sha256sum | cut -c1-64
