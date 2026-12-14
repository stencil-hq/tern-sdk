# longrun

Notices commands that keep you waiting. When a command line runs for 15
seconds or longer, a toast says so when it ends ("cargo build --release
finished in 1m 12s", or "failed after" with the exit status), and the
command joins a history of the last 50 slow commands.

- **Slow Commands block**: the commands running now with live elapsed
  times, then the history (command, directory, duration, status, when).
  `↑`/`↓` (or `j`/`k`) select, `Enter` copies the command line, `c` clears
  the history, `+`/`-` move the threshold by 5 seconds. A bar chart of the
  durations sits above the history: hover a bar to read its command, click
  it to select it. Drag the scrubber in the footer to set the threshold
  from 5 seconds to 10 minutes. Copy and Clear also list in the command
  palette while the block has focus.
- **Show slow commands**: a palette command, bound to `cmd+alt+shift+l`
  (`ctrl+alt+shift+l` off macOS), that focuses the block or opens it in a
  new tab.
- **Slow commands widget**: place it in the widget bar (palette › Edit
  widgets…) to see how many commands run past the threshold on the host
  ("2 slow"), with their command lines in its tooltip; clicking it opens
  the block. It renders on the host, so a window on another machine shows
  the host's commands.
- **Status segment**: once the focused pane's command has run for a
  second, the widget bar's Plugin segments widget shows its program and
  running time ("cargo · 42s"), ticking once a second until it ends;
  clicking it opens the block.

Shell integration must be on: the timings come from the shell's prompt
marks.

## Install

```sh
tern plugin install github.com/stencil-hq/tern-sdk/plugins/examples/longrun
```

or, to load a clone in place and reload on every save:

```sh
git clone https://github.com/stencil-hq/tern-sdk
tern plugin link tern-sdk/plugins/examples/longrun
```

The threshold is stored in the plugin's `kv.json` as `threshold_ms`; the
block's `+` and `-` keys change it. Clearing history or changing the threshold
refreshes every open Slow Commands block on that host, even while idle.

The status clock refreshes focus and command liveness from window snapshots
on events and on its one-second ticks. The next command after a plugin reload
works without refocusing; a shell that exits without its next prompt mark
loses its segment and stops the clock. No timer runs for an idle focused pane.
Commands already running when the window half loads are not timed.

Walkthrough: <https://docs.stencil.so/tern/examples/longrun.html>.
