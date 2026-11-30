// Python: if __name__ == "__main__"
import AppKit

if !single_instance() { exit(0) }  // one widget only: a second launch just exits
remove_old_exe()
let nsapp = NSApplication.shared
nsapp.setActivationPolicy(.accessory)
let app = App()
nsapp.run()
