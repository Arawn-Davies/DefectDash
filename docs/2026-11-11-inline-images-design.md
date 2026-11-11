# Inline images in the terminal UI

## Intent

Testers attach screenshots to defect tasks. `defectdash` should show them
without leaving the terminal, including over SSH, with no GPU work in the
process itself: the terminal decodes and composites, the TUI only ships
bytes.

## Scope

- Images attached to the Asana task: form uploads, files dropped on the task,
  and pictures pasted into comments or the description. Asana exposes all of
  them through one list, `GET /tasks/{gid}/attachments`, so a single viewer
  covers "the tester's screenshot" and "pictures in the description".
- Protocols: kitty graphics protocol (kitty, and anything that implements
  it) and iTerm2 inline images (`OSC 1337 File=`). Terminal.app shows a
  message and offers `O` to open the file in the default viewer instead.
- Not in scope: tmux passthrough, Sixel, animated GIFs (first frame only).

## Data

- `AsanaAPI.attachments(forTask:)` returns `[AsanaAttachment]` with `gid`,
  `name`, `downloadUrl`, `viewUrl`, `resourceSubtype`, `size`. GET only.
- The download URL is a signed, expiring link on `asanausercontent.com`.
  It is fetched at view time, never cached to disk, and the Asana bearer
  token is never sent to it.
- Attachments are fetched lazily on first `i` for a defect and kept in
  memory for the session (`UIState.attachments[gid]`). A refresh does not
  clear them; `r` while the viewer is open re-fetches.
- Image bytes are decoded with ImageIO (system framework): any format Apple
  can read becomes one PNG, downscaled so the longer side is at most 1600 px
  to bound bytes over SSH. `kitty` needs PNG or raw RGB; iTerm2 accepts any
  format but gets the same PNG for one code path.

## Terminal detection

`ImageProtocol.detect(environment:)`:

- `DEFECTDASH_IMAGES` = `kitty` | `iterm2` | `none` overrides everything.
- `KITTY_WINDOW_ID` or `KITTY_PID` set, or `TERM` contains `kitty` → kitty.
- `TERM_PROGRAM == iTerm.app` or `LC_TERMINAL == iTerm2` (what iTerm2
  forwards over SSH) → iterm2.
- otherwise none.

Cell size in pixels comes from `TIOCGWINSZ` (`ws_xpixel`/`ws_ypixel`), which
kitty and iTerm2 fill. If they are zero, assume 1:2 cells. The image box is
the largest cols×rows inside the pane that preserves the image aspect.

## Rendering

The text frame is drawn as today. When the viewer is open and its image is
loaded, the detail pane shows one header line (name, index/count, pixel
size) and the rest of the pane is left blank; after the frame is written,
the image is emitted at that rectangle:

- kitty: transmit once per image id (`a=T`, `f=100`, chunked 4096 bytes of
  base64, `q=2` to suppress replies), then `a=p` placements on later frames.
  Closing the viewer deletes all placements (`a=d,d=A`).
- iTerm2: `OSC 1337 ; File=inline=1;width=<c>;height=<r>;preserveAspectRatio=1`
  re-emitted on every frame while open; the next text frame overwrites the
  cells, which clears it.

## Keys

- `i` opens the viewer on the selected defect (first image); again cycles to
  the next image, `I` to the previous. `n`/`p` also cycle while open.
- `Esc`, `h`, `q` close the viewer (`q` does not quit while it is open).
- `O` while open: save the current image to a temp file and `open` it.
- Moving the selection closes the viewer. `z` zooms as usual.

## Tests

- Detection table; kitty/iTerm2 escape encoding (chunking, params, base64);
  fit computation; UIState key handling for open/cycle/close; attachments
  decoding from a synthetic fixture; ImageIO transcode of a generated image.
