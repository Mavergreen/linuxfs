# platform: macOS-only -- types NAME and the password /etc/kcpassword holds into the login window; prints neither
import sys, time
import Quartz as Q
K = [0x7D, 0x89, 0x52, 0x23, 0xD2, 0xBC, 0xDD, 0xEA, 0xA3, 0xB9, 0x1F]
b = bytearray(open('/etc/kcpassword', 'rb').read())
pw = ''.join(chr(c ^ K[i % 11]) for i, c in enumerate(b)).split('\0')[0]
code = dict(zip('asdfghzxcv', range(10)))
code.update({'b': 11, 'q': 12, 'w': 13, 'e': 14, 'r': 15, 'y': 16, 't': 17, '1': 18, '2': 19, '3': 20, '4': 21, '6': 22, '5': 23, '9': 25, '7': 26,
             '8': 28, '0': 29, 'o': 31, 'u': 32, 'i': 34, 'p': 35, 'l': 37, 'j': 38, 'k': 40, 'n': 45, 'm': 46})
def key(c, shift=False):
    if shift:
        Q.CGEventPost(Q.kCGHIDEventTap, Q.CGEventCreateKeyboardEvent(None, 56, True))
    for down in (True, False):
        e = Q.CGEventCreateKeyboardEvent(None, c, down)
        Q.CGEventSetFlags(e, Q.kCGEventFlagMaskShift if shift else 0)
        Q.CGEventPost(Q.kCGHIDEventTap, e)
        time.sleep(0.05)
    if shift:
        Q.CGEventPost(Q.kCGHIDEventTap, Q.CGEventCreateKeyboardEvent(None, 56, False))
def text(s):
    for ch in s:
        key(code[ch.lower()], ch.isupper())
try:
    text(sys.argv[1]); key(48); time.sleep(0.5); text(pw); time.sleep(0.5); key(36)
except Exception:
    print('typing failed: ' + sys.exc_info()[0].__name__); sys.exit(1)
print('typed a name and %d characters' % len(pw))
