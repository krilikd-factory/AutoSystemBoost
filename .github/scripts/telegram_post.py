#!/usr/bin/env python3
"""Post a flashable ASB zip to the owner's Telegram forum.

Test builds go to the "Test" topic, releases to the "Last Release" topic; each kind needs its
own topic id, so a build can never land in the wrong place. Without the token, chat id or the
topic id for this kind the script says so and does nothing. A Telegram error never fails a build.

usage: telegram_post.py test|release <zip> <version>
env:   TG_TOKEN, TG_CHAT, TG_TOPIC (topic id) or TG_ANCHOR (any message already in that
       topic: a silent reply to it reveals the topic id and is deleted at once), RUN_URL
text:  docs/TELEGRAM_POST.txt (test) or docs/TELEGRAM_RELEASE.txt (release); one item per line,
       lines starting with # are skipped.
"""
import html
import json
import os
import re
import subprocess
import sys
import time


BUGS_URL = 'https://t.me/KRILIKD/3'
CAPTION_LIMIT = 1024   # Telegram counts the visible text of a document caption, tags excluded
RELEASES = 'https://github.com/krilikd-factory/%s/releases'


# Post buttons (Bot API: InlineKeyboardButton.style - success = green, primary = blue,
# danger = red). Links live in buttons under the file instead of the caption, like the
# Wild Kernels cards. No colour: Telegram's fixed green/blue/red clash with the KRILIKD tones
# (owner, 05.12.2026); the plain buttons follow the chat's dark theme.
def button(text, url, style=''):
    b = {'text': text, 'url': url}
    if style:
        b['style'] = style
    return b


def keyboard(rows):
    rows = [[b for b in row if b and b.get('url')] for row in rows]
    return json.dumps({'inline_keyboard': [r for r in rows if r]}, ensure_ascii=False, separators=(',', ':'))


def bot_url(token):
    """t.me link of the bot itself (the AI assistant answers there); '' when unknown."""
    name = str((api(token, 'getMe', {}).get('result') or {}).get('username') or '') if token else ''
    return 'https://t.me/' + name if re.fullmatch(r'\w{5,32}', name) else ''


def help_row(token):
    """Bugs topic and the assistant: the last row of every public post."""
    return [button('🐞 Bugs', BUGS_URL), button('🦉 Спросить бота', bot_url(token))]


def buttons(kind, run_url='', token='', release_url=''):
    """Keyboard for an ASB post. test/private: the run; release: the release page."""
    if kind == 'release':
        # build-release.yml passes the release page itself as RUN_URL.
        if not release_url and '/releases/' in (run_url or ''):
            release_url = run_url
        run = run_url if '/actions/runs/' in (run_url or '') else ''
        rows = [[button('🚀 Релиз на GitHub', release_url or RELEASES % 'AutoSystemBoost', '')],
                [button('🔗 Сборка', run), button('📖 Описание', 'https://github.com/krilikd-factory/AutoSystemBoost/blob/main/docs/README.ru.md')]]
    else:
        rows = [[button('🔗 Сборка на GitHub', run_url, '')]]
    if kind != 'private':
        rows.append(help_row(token))
    return keyboard(rows)


def items(path):
    out = []
    try:
        with open(path, encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if line and (not line.startswith('#') or line.startswith('## ')):
                    out.append(html.escape(line))
    except OSError:
        pass
    return out


def identity_line(path=None):
    """The build a post carries: source commit and payload hash from the packaged manifest.
    Three different trees were posted as V66-test29; the version alone cannot tell which one a
    later report came from. Empty when the manifest is unreadable (nothing is invented)."""
    path = path or os.environ.get('ASB_MANIFEST', 'pkg-test/release-manifest.json')
    try:
        with open(path, encoding='utf-8') as f:
            m = json.load(f)
    except (OSError, ValueError):
        return ''
    src, pay = str(m.get('source_commit', '')), str(m.get('payload_sha256', ''))
    if not re.fullmatch(r'[0-9a-f]{40}', src) or not re.fullmatch(r'[0-9a-f]{64}', pay):
        return ''
    return '🧬 source <code>' + src[:12] + '</code> · payload <code>' + pay[:12] + '</code>'


def visible(cap):
    """Length Telegram checks: the text without HTML tags, entities decoded."""
    return len(html.unescape(re.sub(r'<[^>]+>', '', cap)))


def release_blocks(lines):
    """docs/TELEGRAM_RELEASE.txt: '@title ...', '## <emoji> Section', plain lines = bullets,
    '@footer ...'. Returns (title, [(header, [bullets])], footer)."""
    title, footer, blocks = '', '', []
    for ln in lines:
        if ln.startswith('@title '):
            title = ln[7:].strip()
        elif ln.startswith('@footer '):
            footer = ln[8:].strip()
        elif ln.startswith('## '):
            blocks.append((ln[3:].strip(), []))
        else:
            if not blocks:
                blocks.append(('', []))
            blocks[-1][1].append(ln[2:].strip() if ln.startswith(('- ', '• ')) else ln)
    return title, blocks, footer


def render_release(ver, title, blocks, footer, link):
    cap = '<b>' + (title or '🚀 ' + html.escape(ver) + ' в релизе!') + '</b>\n'
    for head, bullets in blocks:
        if not bullets:
            continue
        cap += '\n' + ('<b>' + head + '</b>\n' if head else '')
        cap += '\n'.join('• ' + b for b in bullets) + '\n'
    cap += '\n' + (footer or '⚠️ Благодарю всех тестировщиков! Без вас ничего бы не получилось!')
    return cap + link


def caption(kind, ver, run_url=''):
    # The run and release links are buttons under the post now (buttons()); the caption keeps
    # only the run number, so a screenshot of the post still says which build it was.
    link = ''
    m = re.search(r'/runs/(\d+)', run_url or '')
    if m and kind != 'release':
        link = '\n🔗 Сборка #' + m.group(1)
    if kind == 'release':
        title, blocks, footer = release_blocks(items('docs/TELEGRAM_RELEASE.txt'))
        if not any(b for _, b in blocks):
            blocks = [('', ['Стабильная версия со всеми исправлениями тестовых сборок.', 'Настройки сохраняются при обновлении.'])]
        cap = render_release(ver, title, blocks, footer, link)
        # Over the limit: drop bullets from the end of the longest section, never the title,
        # the footer or the link, so the post never ends in a cut word.
        while visible(cap) > CAPTION_LIMIT:
            longest = max(range(len(blocks)), key=lambda i: len(blocks[i][1]))
            if len(blocks[longest][1]) <= 1:
                blocks.pop()
                if not blocks:
                    break
            else:
                blocks[longest][1].pop()
            cap = render_release(ver, title, blocks, footer, link)
        return cap
    lines = test_lines()[:12]
    while True:
        cap = '🛸 <b>AutoSystemBoost ' + html.escape(ver) + '</b>\n'
        cap += '🧪 Новая тестовая сборка\n\n'
        # The changes fold: the first lines show, the rest opens with a tap.
        cap += '<b>Что нового</b>\n<blockquote expandable>' + '\n'.join('✅ ' + x for x in lines) + '</blockquote>\n'
        cap += '\nПри проблемах пришлите asbdiag и Вечный лог в Bugs — кнопка ниже.'
        ident = identity_line()
        if ident:
            cap += '\n' + ident
        cap += link
        if visible(cap) <= CAPTION_LIMIT or len(lines) <= 1:
            return cap
        lines.pop()


MESSAGE_LIMIT = 4096   # a plain message; the rest of a test changelog rides in one


def split_sections(lines):
    """(lines before the first '## ', [(section, [lines])]). A big build names its changes by
    section; a small one has no section at all."""
    lead, sections = [], []
    for ln in lines:
        if ln.startswith('## '):
            sections.append((ln[3:].strip(), []))
        elif sections:
            sections[-1][1].append(ln)
        else:
            lead.append(ln)
    return lead, [x for x in sections if x[1]]


def test_lines():
    return split_sections(items('docs/TELEGRAM_POST.txt'))[0] or ['Подправил оптимизацию.', 'Подправил WebUI.']


def test_sections():
    return split_sections(items('docs/TELEGRAM_POST.txt'))[1]


def section_messages(sections):
    """The sections as messages of at most MESSAGE_LIMIT, each section whole in its own folded
    quote; only a section longer than one message is cut, between its lines."""
    def block(head, lines):
        return '<b>' + head + '</b>\n<blockquote expandable>' + '\n'.join('• ' + x for x in lines) + '</blockquote>'
    parts = []
    for head, lines in sections:
        part = []
        for ln in lines:
            if part and visible(block(head, part + [ln])) > MESSAGE_LIMIT - 200:
                parts.append(block(head, part))
                part = []
            part.append(ln)
        parts.append(block(head, part))
    out = []
    for p in parts:
        if out and visible(out[-1] + '\n\n' + p) <= MESSAGE_LIMIT - 200:
            out[-1] += '\n\n' + p
        else:
            out.append(p)
    n = len(out)
    return ['📋 <b>Что нового%s</b>\n\n%s' % (' · %d из %d' % (i + 1, n) if n > 1 else '', m) for i, m in enumerate(out)]


def overflow(ver, run_url=''):
    """Test changelog lines the caption could not hold. test44 dropped six of eight lines
    (the Smart lag fix among them) without a word: they now follow as a reply to the post."""
    shown = caption('test', ver, run_url).count('✅ ')
    return test_lines()[shown:]


def overflow_text(rest):
    """The reply: a heading and the lines in a folded quote, within one message."""
    while rest:
        text = ('<b>Что нового (продолжение)</b>\n<blockquote expandable>'
                + '\n'.join('✅ ' + x for x in rest) + '</blockquote>')
        if visible(text) <= MESSAGE_LIMIT or len(rest) <= 1:
            return text
        rest = rest[:-1]
    return ''


def main():
    if len(sys.argv) == 3 and sys.argv[1] == 'probe':
        token, chat = os.environ.get('TG_TOKEN', '').strip(), os.environ.get('TG_CHAT', '').strip()
        if token and chat and sys.argv[2].isdigit():
            topic_of(token, chat, sys.argv[2])
        return 0
    if len(sys.argv) != 4 or sys.argv[1] not in ('test', 'release'):
        print(__doc__)
        return 0
    kind, zip_path, ver = sys.argv[1:]
    token, chat, topic, anchor, run_url = (os.environ.get(k, '').strip() for k in
                                           ('TG_TOKEN', 'TG_CHAT', 'TG_TOPIC', 'TG_ANCHOR', 'RUN_URL'))
    if not token or not chat:
        print('::notice::Telegram token or chat id is not set - nothing posted')
        return 0
    if not topic.isdigit() and anchor.isdigit():
        topic = topic_of(token, chat, anchor)
    if not topic.isdigit():
        print('::notice::Telegram topic for %s builds is not known - nothing posted' % kind)
        return 0
    if not os.path.isfile(zip_path):
        print('::warning::%s not found - nothing posted' % zip_path)
        return 0
    cap = caption(kind, ver, run_url)
    print(cap)
    release_url = os.environ.get('RELEASE_URL', '').strip()
    keys = buttons(kind, run_url, token, release_url)
    base = {'chat_id': chat, 'message_thread_id': topic, 'parse_mode': 'HTML'}
    posted_id, ok = '', False
    banner = os.environ.get('TG_BANNER', 'docs/assets/brand/social/asb-telegram.png').strip()
    if kind == 'release' and banner and os.path.isfile(banner):
        # Release: the banner carries the text and the buttons, the zip follows as a reply.
        # The post looks the same in every client and no longer depends on the preview card
        # GitHub draws for the release link (owner, 06.12.2026).
        code, body = upload(token, 'sendPhoto', dict(base, caption=cap, reply_markup=keys),
                            'photo', banner)
        if code == '200' and body.get('ok'):
            posted_id = str((body.get('result') or {}).get('message_id', ''))
            note = ('📦 <code>' + html.escape(os.path.basename(zip_path)) + '</code>\n'
                    'Установка: менеджер root → Модули → Установить из хранилища.')
            fields = dict(base, caption=note,
                          reply_markup=keyboard([[button('🚀 Релиз на GitHub', release_url
                                                        or release_link(run_url))]]))
            if posted_id.isdigit():
                fields['reply_parameters'] = json.dumps({'message_id': int(posted_id)})
            code, body = upload(token, 'sendDocument', fields, 'document', zip_path)
            ok = code == '200'
            if not ok:
                print('::warning::banner posted, the zip was refused (HTTP %s): %s'
                      % (code, str(body.get('description', ''))[:200]))
        else:
            print('::warning::banner post refused (HTTP %s): %s - posting the zip alone'
                  % (code, str(body.get('description', ''))[:200]))
    if not posted_id:
        code, body = upload(token, 'sendDocument', dict(base, caption=cap, reply_markup=keys),
                            'document', zip_path)
        ok = code == '200'
        posted_id = str((body.get('result') or {}).get('message_id', '')) if ok else ''
        if not ok:
            # ::error:: so a lost post shows on the run page, not only inside the step log.
            print('::error::the post did not reach Telegram (HTTP %s): %s' % (code or '000', str(body.get('description', ''))[:200]))
            explain_chat(token, chat, topic)
            return 0
    if ok:
        print('Posted %s to Telegram (%s topic)' % (zip_path, kind))
    rest = overflow(ver, run_url) if kind == 'test' else []
    if ok and rest:
        text = overflow_text(rest)
        print('::warning::%d changelog line(s) did not fit the 1024-character caption; '
              'they follow as a reply (%d sent)' % (len(rest), text.count('✅ ')))
        fields = dict(base, text=text)
        if posted_id.isdigit():
            fields['reply_parameters'] = json.dumps({'message_id': int(posted_id)})
        r = api(token, 'sendMessage', fields)
        if not r.get('ok'):
            print('::warning::the changelog reply was refused: %s' % str(r.get('description', ''))[:160])
    if ok and kind == 'test':
        messages = section_messages(test_sections())
        sent = sum(send_reply(token, dict(base, text=m, disable_notification='true'), posted_id) for m in messages)
        if messages:
            print('%s::%d of %d changelog message(s) sent by section'
                  % ('::notice' if sent == len(messages) else '::error', sent, len(messages)))
    if os.environ.get('TG_PIN', '').strip().lower() in ('1', 'true', 'yes') and posted_id.isdigit():
        r = api(token, 'pinChatMessage', {'chat_id': chat, 'message_id': posted_id,
                                          'disable_notification': 'false'})
        if r.get('ok'):
            print('Pinned the post (members notified)')
        else:
            print('::warning::could not pin the post: %s' % str(r.get('description', ''))[:160])
    return 0


def send_reply(token, fields, posted_id):
    """One message under the post. Only "too many requests" is tried again: a message whose
    answer was lost may have landed, and a second copy in the group is worse than a gap."""
    if posted_id.isdigit():
        fields['reply_parameters'] = json.dumps({'message_id': int(posted_id)})
    for _ in range(3):
        r = api(token, 'sendMessage', fields)
        wait = int((r.get('parameters') or {}).get('retry_after', 0) or 0)
        if r.get('ok') or not wait:
            break
        time.sleep(min(wait, 60) + 1)
    if not r.get('ok'):
        print('::warning::a changelog message was refused: %s' % str(r.get('description', 'no answer'))[:160])
    return bool(r.get('ok'))


def release_link(run_url):
    return run_url if '/releases/' in (run_url or '') else RELEASES % 'AutoSystemBoost'


def upload(token, method, fields, file_field, path):
    """multipart call with one file; returns (http code, parsed body). Never raises.
    test47 (10.12.2026): the runner could not reach Telegram once (HTTP 000) and the post was
    lost behind a quiet warning. No answer, 429 and 5xx are now tried again, up to 4 times."""
    waits = [int(x) for x in os.environ.get('TG_RETRY_WAITS', '10,30,60').split(',') if x.strip().isdigit()]
    code, body = '', {}
    for attempt in range(len(waits) + 1):
        code, body, err = upload_once(token, method, fields, file_field, path)
        if code == '200' or not (code in ('', '000', '429') or code.startswith('5')):
            break
        if attempt == len(waits):
            break
        wait = waits[attempt]
        if code == '429':
            wait = max(wait, int((body.get('parameters') or {}).get('retry_after', 0) or 0))
        print('::warning::Telegram %s: HTTP %s%s - trying again in %d s (attempt %d of %d)'
              % (method, code or '000', (' (' + err + ')') if err else '', wait, attempt + 2, len(waits) + 1))
        time.sleep(wait)
    return code, body


def upload_once(token, method, fields, file_field, path):
    cmd = ['curl', '-sS', '--connect-timeout', '20', '-o', 'tg_out.json', '-w', '%{http_code}']
    for k, v in fields.items():
        cmd += ['--form-string', '%s=%s' % (k, v)]
    cmd += ['-F', '%s=@%s' % (file_field, path), 'https://api.telegram.org/bot%s/%s' % (token, method)]
    err = ''
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
        code = p.stdout.strip()
        # curl's own reason (connect, DNS, TLS); the token is cut out in case the URL is echoed.
        err = (p.stderr or '').strip().splitlines()[-1][:160].replace(token, '***') if (p.stderr or '').strip() else ''
    except Exception as e:
        print('::warning::Telegram request failed: %s' % type(e).__name__)
        return '', {}, type(e).__name__
    body = {}
    try:
        with open('tg_out.json', encoding='utf-8') as f:
            body = json.load(f)
        os.remove('tg_out.json')
    except Exception:
        pass
    return code, body, err


def api(token, method, fields):
    cmd = ['curl', '-sS']
    for k, v in fields.items():
        cmd += ['--form-string', '%s=%s' % (k, v)]
    cmd.append('https://api.telegram.org/bot%s/%s' % (token, method))
    try:
        return json.loads(subprocess.run(cmd, capture_output=True, text=True, timeout=60).stdout or '{}')
    except Exception:
        return {}


def topic_of(token, chat, anchor):
    """Topic id of the forum topic holding message <anchor>.

    The Bot API cannot look a message up, but a reply lands in the replied message's topic
    and Telegram returns that topic id. The probe is silent and deleted straight away."""
    r = api(token, 'sendMessage', {'chat_id': chat, 'text': '·', 'disable_notification': 'true',
                                   'reply_parameters': json.dumps({'message_id': int(anchor)})})
    msg = r.get('result') or {}
    if not msg:
        print('::warning::topic lookup by message %s failed: %s' % (anchor, str(r.get('description', ''))[:160]))
        return ''
    api(token, 'deleteMessage', {'chat_id': chat, 'message_id': str(msg.get('message_id', ''))})
    tid = msg.get('message_thread_id')
    if not tid or not msg.get('is_topic_message'):
        print('::warning::message %s is not inside a topic - nothing posted' % anchor)
        return ''
    print('::notice::message %s is in topic %s' % (anchor, tid))
    return str(tid)


def explain_chat(token, chat, topic):
    """On a failed post, say which chat the bot reached and whether it has topics."""
    try:
        out = subprocess.run(['curl', '-sS', '--form-string', 'chat_id=' + chat,
                              'https://api.telegram.org/bot%s/getChat' % token],
                             capture_output=True, text=True, timeout=30).stdout
        r = json.loads(out).get('result') or {}
        if not r:
            print('::warning::the bot cannot see the chat set as TELEGRAM_CHAT_ID (wrong id, or the bot is not a member)')
            return
        print('::notice::chat seen by the bot: type=%s title=%s username=%s forum=%s; topic asked: %s' % (
            r.get('type'), r.get('title'), r.get('username') or '-', r.get('is_forum', False), topic))
    except Exception as e:
        print('::warning::getChat failed: %s' % type(e).__name__)


if __name__ == '__main__':
    sys.exit(main())
