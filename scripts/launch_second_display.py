import ctypes, sys, time
ctypes.windll.user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))  # PER_MONITOR_AWARE_V2: physical coords
user32 = ctypes.windll.user32
user32.SetWindowPos.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint]
class RECT(ctypes.Structure):
    _fields_ = [("left", ctypes.c_long), ("top", ctypes.c_long), ("right", ctypes.c_long), ("bottom", ctypes.c_long)]
class POINT(ctypes.Structure):
    _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]
class MONITORINFO(ctypes.Structure):
    _fields_ = [("cbSize", ctypes.c_ulong), ("rcMonitor", RECT), ("rcWork", RECT), ("dwFlags", ctypes.c_ulong)]
def find(part):
    out=[]
    CB=ctypes.WINFUNCTYPE(ctypes.c_bool,ctypes.c_void_p,ctypes.c_void_p)
    def cb(h,lp):
        n=user32.GetWindowTextLengthW(h)
        if n>0:
            b=ctypes.create_unicode_buffer(n+1); user32.GetWindowTextW(h,b,n+1)
            if part.lower() in b.value.lower(): out.append(h)
        return True
    user32.EnumWindows(CB(cb),0); return out

mons=[]
MCB=ctypes.WINFUNCTYPE(ctypes.c_bool,ctypes.c_void_p,ctypes.c_void_p,ctypes.POINTER(RECT),ctypes.c_void_p)
def mcb(hmon, hdc, rect, lp):
    mi=MONITORINFO(cbSize=ctypes.sizeof(MONITORINFO))
    user32.GetMonitorInfoW(hmon, ctypes.byref(mi))
    mons.append((mi.rcMonitor, mi.rcWork))
    return True
user32.EnumDisplayMonitors(0,0,MCB(mcb),0)
for i,(m,w) in enumerate(mons):
    print(f"monitor{i}: monitor {m.left},{m.top} {m.right-m.left}x{m.bottom-m.top} work {w.left},{w.top} {w.right-w.left}x{w.bottom-w.top}")
# second screen: prefer 1920x1080, else left<0, else index 1
target=None
for m,w in mons:
    if (m.right-m.left)==1920 and (m.bottom-m.top)==1080: target=(m,w); break
if target is None:
    for m,w in mons:
        if m.left<0: target=(m,w); break
if target is None and len(mons)>1: target=mons[1]
mon,work=target
print("target monitor:", mon.left, mon.top, mon.right-mon.left, "x", mon.bottom-mon.top)
# wait for host window
host=None
for _ in range(30):
    wins=find("Android Desktop")
    if wins: host=wins[0]; break
    time.sleep(0.5)
if not host:
    print("HOST NOT FOUND"); sys.exit(1)
user32.ShowWindow(host,9)
time.sleep(0.3)
# place at 1920x1080 (or work area if smaller) on target monitor
cx=work.right-work.left; cy=work.bottom-work.top
user32.SetWindowPos(host, None, work.left, work.top, cx, cy, 0x0040|0x0004)
time.sleep(0.5)
# Maximize: fills the target monitor's work area even when the host
# process is DPI-virtualized (raw SetWindowPos gets scaled by the
# primary display's scale factor and lands at half size).
user32.ShowWindow(host, 3)  # SW_MAXIMIZE
time.sleep(0.8)
r=RECT(); user32.GetWindowRect(host, ctypes.byref(r))
print(f"host placed: hwnd={host} rect={r.left},{r.top} {r.right-r.left}x{r.bottom-r.top}")
