import ctypes, sys, time

user32 = ctypes.windll.user32
x, y = int(sys.argv[1]), int(sys.argv[2])
user32.SetCursorPos(x, y)
time.sleep(0.15)
user32.mouse_event(0x0002, 0, 0, 0, 0)  # left down
time.sleep(0.05)
user32.mouse_event(0x0004, 0, 0, 0, 0)  # left up
print("clicked", x, y)
