# Key Remapping

Key Overrides reassign the three keys on the built-in keyboard that are worth more than what they do:
**Caps Lock**, **Right Command** and **Right Option**. Each has a switch for ⌃, ⌥, ⇧ and ⌘ and holds
whichever are on, so ⌃⌥⇧⌘ makes one Hyper and ⌃⌥⇧ makes one Meh. With none on, the key is the one
macOS knows. Caps Lock with any on is also Escape when tapped, and turns H J K L into ← ↓ ↑ → while
held.

Tinycast does it below every event tap, by taking the built-in keyboard over and retyping it through a
virtual one, so an override keeps working where a `CGEventTap` goes blind: Secure Input, a stalled main
thread, a missed modifier release. External keyboards are left alone.

The virtual keyboard is pqrs's [Karabiner-DriverKit-VirtualHIDDevice][driver], the driver
Karabiner-Elements and kanata use. It is installed separately and signed by its author, which is what
spares Tinycast a DriverKit entitlement: the driver's commands only have to come from root. Karabiner-Elements
itself is not needed.

| Without the driver | Why it isn't enough |
| --- | --- |
| `hidutil` or System Settings | Swaps one key for one key; nothing on tap, on hold or in combination |
| `CGEventTap` | Blind under Secure Input, and macOS disables a tap that stalls |
| Our own virtual device | Needs a CoreHID or DriverKit entitlement Apple grants case by case |

[driver]: https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice

## Invariants

- **The helper holds the keyboard only while every report can reach the virtual one.** It seizes once
  the driver reports the virtual keyboard ready and releases the moment that stops being true, so a
  dead driver gives the keyboard back instead of swallowing it. `RemapWorker.wantsKeyboard` is that
  rule, and "ready" expires: the daemon answers every request at once, so any request unanswered
  for a second, ten seconds without a byte, or a write blocked for half a second drops the connection
  and with it the keyboard.
- **The keyboard is held only while Tinycast holds a session.** The helper is configured over XPC, and
  the session closing — a quit, a crash, a switch to another account, every override
  turned off — releases it. A stale session closing after a newer one took over releases nothing
  (`HelperMailbox.closeSession`).
- **A stalled keyboard thread kills the helper.** `HelperWatchdog` exits once the thread has not
  ticked for two seconds while the keyboard is held — armed from before the device is opened until it
  is closed — because the kernel frees a seized device when its process dies, and launchd starts a
  fresh helper on Tinycast's next message. A hang must never look like a dead keyboard.
- **The engine is pure, and the only owner of what goes out.** `Model/` compiles into the app, the
  helper and `key-remap-test`; nothing in it touches IOKit, a socket or a clock.
- **Report bytes match the driver's packed C++ structs exactly.** The daemon drops a request whose size
  is wrong without saying so, which would look like a keyboard that types nothing.
  `key-remap-test` pins them with bytes written out by hand.

## Pieces

| Where | What |
| --- | --- |
| `Model/HIDUsage`, `VirtualHIDReport` | A usage page and usage; a report as the driver lays it out |
| `Model/VirtualHIDWireFormat` | The daemon's client protocol: frames, requests, status pushes |
| `Model/TopRowMap` | The built-in keyboard's F-key → system-action table |
| `Model/KeyRemapEngine` | Seized input → virtual reports: chords, Caps Lock, the top row |
| `Model/KeyRemapConfiguration`, `KeyRemapHelperInterface` | What crosses XPC, and the shared names |
| `Service/KeyRemapManager` | The app side: registers the helper, configures it, reports its health |
| `Helper/` | The root LaunchDaemon, built as the `TinycastKeyboardHelper` target |

## The helper

`TinycastKeyboardHelper` ships in `Contents/Helpers/` and runs as root, registered with
`SMAppService.daemon`. A build step writes its plist into `Contents/Library/LaunchDaemons/` with the
label `<bundle id>.keyboard-helper`, so Tinycast Dev runs a helper of its own. The app connects with a
privileged `XPCSession`; each side checks the other is signed by the same team, and the helper also
checks the client is the app that owns it. **A self-signed build has no team, so it cannot use the
helper at all** — remapping needs a build signed by an Apple team.

The helper is launched on demand rather than kept alive. Tinycast sends its configuration every
second, which is also how a helper launchd restarted gets it back; the helper exits after thirty idle
seconds, and at once when its own executable is replaced, so an updated app never talks to an old
helper. Turning every override off only closes the session — the registration, and the approval with it,
stays.

Everything on the keyboard path lives on one thread, `RemapWorker`'s: the seized device's
`IOHIDQueue`, the driver socket, the engine, a 250 ms tick and the one-shot timer that ends a Caps Lock
tap. Ordinary input stays on that thread.
`HelperMailbox` exchanges configuration and status with the XPC sessions on each tick.

For the [⌃⌘Space fallback](hotkeys.md#overriding-a-macos-shortcut), the worker checks the current
owner in the mailbox on that exact chord. It sends only the override identifier over the existing
XPC session. A successful send consumes Space through release. A missing recipient or failed send
lets Space through. Clearing the override invalidates the identifier without resetting held keys.

The seize reads input through an `IOHIDQueue` over every input element: a device-level value callback
received nothing once the built-in keyboard was seized.

### Permissions

The seize is an **Input Monitoring** check on the helper itself. macOS does not attribute it to
Tinycast, and a root daemon cannot prompt, so the user adds `Contents/Helpers/TinycastKeyboardHelper`
to the list by hand; each copy of Tinycast at its own path needs its own entry. Without it the seize
fails with `kIOReturnNotPermitted`, and Settings offers to reveal the helper beside the pane. A refusal
sticks for the life of the process — `IOHIDCheckAccess` included — so while refused the helper asks
TCC through a fresh copy of itself each second (`--check-input-monitoring`, which only sets its exit
status) and exits once granted; launchd starts one that can seize on Tinycast's next message, about two
seconds after the grant. Turning a key on also asks the user to allow the helper once under **Login
Items & Extensions**.

## The driver protocol

pqrs ships a C++ client; Tinycast speaks the protocol itself rather than vendoring it and its
dependencies. The daemon listens on a root-only stream socket. A frame is a big-endian `UInt32`
length, a kind byte, and for requests and responses a big-endian `UInt64` id; a request's body is the
client protocol version (`UInt16`, native order), a request byte, then the report or parameters packed
as the driver's structs. The daemon pushes status changes as requests of its own, each of which wants
an empty response, and closes a client it has not heard from, so the helper heartbeats every three
seconds.

**The protocol version is pinned to 7**, which driver v8 speaks. The daemon answers any other version
with nothing, and v7 changed the transport outright, so a driver update can break remapping. An empty
answer to the keyboard's initialization is that rejection — initialization otherwise answers with
statuses — and Settings reports it as an unsupported driver, as it does the daemon's own
`driver_version_mismatched`, which compares the daemon with the driver extension instead.

The helper starts pqrs's daemon itself when nothing answers the socket, rather than registering it as
a second login item; when Karabiner-Elements is installed, its daemon answers and is used instead.

**The virtual keyboard presents as an Apple Aluminum keyboard**, as Karabiner-Elements' does: product
`0x024F`, `0x0250` or `0x0251` for the built-in keyboard's ANSI, ISO or JIS `StandardType`, since
Apple's driver translates layout-specific keys by type. With Apple's ids macOS attaches that driver,
which marks the keyboard as having a Globe key and brings the fn layer for the arrows, Delete and
Return; with pqrs's default ids, fn+← arrived as a plain ←. Apple keyboards also ignore a brief Caps
Lock press, so the helper overrides that delay to zero on the virtual keyboard, as Karabiner-Elements does. Each seize starts and ends with a keyboard reset, so nothing
the virtual keyboard still held from an earlier one survives it.

## The engine

`KeyRemapEngine` keeps what is down per report kind and emits only the reports that changed.

- A **bound key** never reaches the virtual keyboard. While held it ORs its modifiers — the left-side
  bits, which every consumer reads as fully pressed — into the keyboard report.
- Every other key, modifier, Globe and media key passes through on its own page.

### Caps Lock

Caps Lock is a tap until something says otherwise, and nothing goes out while it might still be one:

- **Released within 250 ms with no other key pressed since**, it taps Escape. A letter that was already
  down when it was pressed can lift in between without spoiling the tap. It never lifts an Escape the
  user is physically holding.
- **Held past 250 ms**, it presses its modifiers, so Control-click and a held ⌘ work. `tapDeadline` is
  when, and the worker's timer calls `settle` then; an input that arrives later than the deadline
  settles it first, so a late timer can't turn a hold into a tap.
- **Another key ends the wait at once.** The modifiers go out in a report of their own before the key, so
  a fast ⌃C is never a bare c.
- **H J K L are arrows**, by position. The modifiers lift first, so an arrow is bare; ⇧, ⌥, ⌘ and Globe
  held as well join it (⇧ selects, ⌥ moves by words). Any other key lifts the arrows and brings the
  modifiers back.

`sent` remembers what each key went out as, so a key lifts as what it was pressed as, whichever of the
two is let go first. `releaseAll` forgets a pending tap instead of sending it: a restart must not type.

Two limits follow from the order of events, not from the timer. Caps Lock then J, rolled quickly in Vim,
is ↓ and not Escape then j; and a click inside the first 250 ms carries no modifier, because the
trackpad is not the engine's to see.

### The top row

The built-in keyboard reports its top row as plain F1–F12; turning them into brightness, Mission
Control, Spotlight, Dictation and the media keys is its own driver's job, and that driver is bypassed
by the seize. The virtual keyboard's driver would do it with the Aluminum keyboard's older table, so
the engine does it instead, from `FnFunctionUsageMap` — the table the built-in keyboard's driver
publishes in the registry, read at seize time.

The engine sends the action exactly where the built-in driver would: when fn is held **and** "Use F1,
F2, etc. keys as standard function keys" is on, or neither is. Otherwise the plain F-key goes out, in
a state where the virtual keyboard's driver leaves it alone. A key's release matches its press, even
if fn moved in between.

## Setup

1. Install the driver package from its releases page and run its manager's `activate`, approving the
   driver extension under **Login Items & Extensions → Driver Extensions**.
2. Choose an override in **Settings → General → Key Overrides**, and allow the helper when asked.
3. Add the helper under **Privacy & Security → Input Monitoring** when Settings asks; the keyboard is
   taken over within a couple of seconds.
