import tkinter as tk

from ttkbootstrap import ttk


class WindowsUpdateProgressWindow:
    def __init__(self, parent):
        self.window = tk.Toplevel(parent)
        self.window.title("Windows Update")
        self.window.transient(parent)
        self.window.resizable(False, False)
        self.window.protocol("WM_DELETE_WINDOW", lambda: None)

        frame = ttk.Frame(self.window, padding=18)
        frame.pack(fill="both", expand=True)
        self.phase = ttk.Label(frame, text="Waiting for Windows administrator approval…")
        self.phase.pack(anchor="w")
        self.title = ttk.Label(frame, wraplength=470, justify="left")
        self.title.pack(fill="x", pady=(6, 10))
        self.bar = ttk.Progressbar(frame, mode="indeterminate", length=470)
        self.bar.pack(fill="x")
        self.bar.start(12)
        self.count = ttk.Label(frame)
        self.count.pack(anchor="w", pady=(8, 0))
        self.close = ttk.Button(frame, text="Close", state="disabled", command=self.window.destroy)
        self.close.pack(anchor="e", pady=(14, 0))
        self.last = None

    def show(self, progress):
        self.last = progress
        phases = {
            "preparing": "Preparing Windows Update",
            "setup": "Setting up PSWindowsUpdate",
            "checking": "Checking for Windows updates",
            "download": "Downloading",
            "install": "Installing",
            "finished": "Finishing Windows Update",
        }
        phase = phases[progress.phase]
        if progress.percent is not None:
            self.bar.stop()
            self.bar.configure(mode="determinate", value=progress.percent)
            phase = f"{phase} · {progress.percent}%"
        elif self.bar["mode"] != "indeterminate":
            self.bar.configure(mode="indeterminate")
            self.bar.start(12)
        self.phase.configure(text=phase)
        self.title.configure(text=progress.title)
        if progress.total is not None:
            self.count.configure(text=f"{progress.completed} of {progress.total} updates installed")

    def finish(self, outcome, detail=""):
        self.bar.stop()
        self.title.configure(text=detail)
        if outcome == "success":
            progress = self.last
            self.phase.configure(text="Windows Update finished")
            if progress is None or progress.phase != "finished":
                self.title.configure(text="Check Windows Update history for details.")
            elif progress.total == 0:
                self.title.configure(text="No Windows updates are available.")
            elif progress.reboot:
                self.title.configure(text="Windows requires a restart to finish updating.")
            if progress and progress.phase == "finished" and progress.completed == progress.total:
                self.bar.configure(mode="determinate", value=100)
        else:
            self.phase.configure(text="Windows Update cancelled" if outcome == "cancelled"
                                 else "Windows Update interrupted")
        self.close.configure(state="normal")
        self.window.protocol("WM_DELETE_WINDOW", self.window.destroy)
