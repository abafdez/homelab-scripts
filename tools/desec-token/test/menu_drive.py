"""Run desec-token.sh in a pseudo-terminal and answer its prompts, like a
person at the keyboard would. Used by run.sh to test the rules menu (plain
mode: the line prompts; whiptail dialogs can't be scripted reliably).

    python3 menu_drive.py SCRIPT [ARGS...] -- PROMPT ANSWER [PROMPT ANSWER...]

Each PROMPT is waited for (text that appears after the previous answer),
then ANSWER and Enter are typed. ANSWER "^D" sends end-of-input instead.
The environment is passed on (DESEC_API, DESEC_ADMIN_TOKEN, ...). Prints
the whole session, escape codes removed, and exits with the script's
status, or 3 if a prompt never came.
"""
import os, pty, re, select, sys, time

argv = sys.argv[1:]
sep = argv.index("--")
cmd, dialog = argv[:sep], argv[sep + 1:]
pairs = list(zip(dialog[0::2], dialog[1::2]))

pid, fd = pty.fork()
if pid == 0:                       # the child: the script, with the pty as its terminal
    os.execvp("bash", ["bash"] + cmd)

out = b""
def read_for(seconds):
    """Collect output for up to SECONDS; False once the script has exited."""
    global out
    end = time.time() + seconds
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                data = os.read(fd, 65536)
            except OSError:
                return False
            if not data:
                return False
            out += data
    return True

def clean(b):
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", b.decode("utf-8", "replace")).replace("\r", "")

status = 0
for prompt, answer in pairs:
    start = len(out)
    deadline = time.time() + 30
    while prompt not in clean(out[start:]):
        if time.time() > deadline or not read_for(0.2):
            print(clean(out))
            print(f"menu_drive: prompt {prompt!r} never came", file=sys.stderr)
            sys.exit(3)
    time.sleep(0.2)                # let the prompt finish drawing
    os.write(fd, b"\x04" if answer == "^D" else answer.encode() + b"\r")

end = time.time() + 120            # the rest, until the script exits
while read_for(1):
    if time.time() > end:
        os.kill(pid, 9)
        print(clean(out))
        print("menu_drive: the script didn't finish", file=sys.stderr)
        sys.exit(3)
_, st = os.waitpid(pid, 0)
print(clean(out))
sys.exit(os.waitstatus_to_exitcode(st))
