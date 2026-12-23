# th5p4-linux

Scripts for the ThinkPad T1g Gen 8 + TH5P4 + RTX 5070 Ti eGPU workflow on Linux.

Run commands from the repository root (relative paths below).

## Current TB5 kernel arguments

The working Path 1c configuration uses:

```text
pcie_ports=native pcie_aspm=off pcie_port_pm=off thunderbolt.clx=0 thunderbolt.host_reset=0 pci=assign-busses,realloc=on,hpbussize=0x0c,hpmmiosize=2M,hpmmioprefsize=1G
```

Do not add `pci=nocrs`: it was tested and caused an early boot panic/hang with blinking Caps Lock on this machine.

## `egpu-cycle`

Safe software detach/attach helper for the eGPU (port-agnostic; works on the right-side TB4 port and, with the TB5 layout below, either left TB5 slot: top-left Slot 1 or bottom-left Slot 3).

```bash
sudo ./egpu-cycle detach          # stop holders, unload NVIDIA, wait for unplug, auto-restore internal RTX 5070
sudo ./egpu-cycle detach --no-wait # return after unloading; run attach later
sudo ./egpu-cycle attach          # restore GPU(s), services and CDI
sudo ./egpu-cycle cycle           # detach then attach with cable connected
```

When the TB5 JHL9580 topology is present, `egpu-cycle` also calls `./egpu-tb5-mode`:

- `detach`: after the eGPU disappears physically, calls `egpu-tb5-mode restore` before restoring the internal RTX 5070.
- `attach`: if an unbound eGPU is present, calls `egpu-tb5-mode prepare` before loading NVIDIA; if the eGPU is absent, calls `egpu-tb5-mode restore`.
- `detach --no-wait` followed later by `attach` after unplugging also performs the restore.

`egpu-cycle` is a no-op for the TB5 helper when the TB5 topology is absent or the eGPU is on the right-side TB4 port.

Do not run `nvidia-smi`, `nvtop`, or `egpu-cycle status` while detached: opening `/dev/nvidiactl` autoloads the NVIDIA modules.

## `egpu-tb5-mode`

TB5 JHL9580 memory-window helper for the two left-side Thunderbolt 5 ports.

TB5 topology on this laptop:

```text
00:06.2  Intel Arrow Lake-H root port (128M non-prefetchable window)
└─ 04:00.0  Intel JHL9580 Thunderbolt 5 host bridge
   ├─ 05:00.0 → 06:00.0  Thunderbolt NHI
   ├─ 05:01.0  TB5 Slot 1 (left-top)     63M baseline
   ├─ 05:02.0  shared USB bridge (1M) → xhci_hcd (8086:5782, dynamic BDF; 13:00.0 baseline)
   └─ 05:03.0  TB5 Slot 3 (left-bottom)  63M baseline
```

Commands:

```bash
sudo ./egpu-tb5-mode status    # show Slot1/USB/Slot3 windows, eGPU, xHCI, autoprobe
sudo ./egpu-tb5-mode prepare   # repack top-left Slot1 or bottom-left Slot3, whichever has the eGPU
sudo ./egpu-tb5-mode restore   # restore all TB5 ports after eGPU removal
```

`prepare`:

- only acts when the eGPU (`10de:2c05`) is under top-left Slot 1 (`05:01.0`) or bottom-left Slot 3 (`05:03.0`);
- detects the occupied slot, disables PCI driver autoprobe temporarily, removes the other TB5 slot + the shared USB bridge (`05:02.0`), repacks via `04:00.0` rescan, verifies the target slot's 67M/69M window and GPU binding, then restores autoprobe and refreshes CDI;
- when the target is top-left Slot1, bottom-left Slot3 and the USB bridge are temporarily unavailable; when the target is bottom-left Slot3, top-left Slot1 and USB are temporarily unavailable;
- The USB bridge (`05:02.0`) is always removed because its 1M window at `83f00000` fragments the 127M window; the other TB5 slot is removed too so the target slot can receive the full 67/69M window.

`restore`:

- refuses while any eGPU (10de:2c05) is present;
- rescans `04:00.0` to re-add `05:01.0`, `05:02.0`, `05:03.0` and restore baseline windows:
  `05:01.0` 63M, `05:02.0` 1M, `05:03.0` 63M;
- verifies the xHCI controller (`8086:5782` under `05:02.0`, dynamic BDF) is bound to `xhci_hcd` so left-side USB is restored.

## Working TB5 Path 1c workflow

1. Boot with TH5P4 unplugged.
2. Remove the left-top target and USB bridge:

```bash
echo 1 | sudo tee /sys/bus/pci/devices/0000:05:01.0/remove
echo 1 | sudo tee /sys/bus/pci/devices/0000:05:02.0/remove
```

3. Plug TH5P4 into the **left-bottom** TB5 port. Allow about 80–100 seconds for the dock to reappear after a physical replug.
4. Verify:

```bash
lspci -vv -s 05:03.0 | grep -E 'Bus:|Memory behind bridge'
BDF=$(lspci -Dn | awk '$3=="10de:2c05"{print $1; exit}')
echo "eGPU BDF: $BDF"
[ -n "$BDF" ] && lspci -nnk -s "$BDF"
nvidia-smi -L
```

Expected with `hpbussize=0x0c` and `hpmmiosize=2M`:

- `05:03.0` expands from 63M to 67M: `80000000-842fffff`;
- GPU BAR0 is `80000000-83ffffff`;
- GPU BDF may change after bus renumbering (for example `16:00.0`; do not hardcode `3d:00.0`);
- `nvidia-smi -L` lists both the internal RTX 5070 Laptop GPU and the RTX 5070 Ti.

While a TB5 eGPU is active, the **other** left TB5 slot (`05:01.0` if bottom-left is used, or `05:03.0` if top-left is used) and the shared left-side USB xHCI bridge (`05:02.0`; dynamic BDF, `13:00.0` baseline) are intentionally unavailable. The right-side native TB4 port (`00:07.0`) and internal USB remain unaffected. Use `sudo ./egpu-cycle detach` and unplug to restore the full topology: `egpu-cycle` calls `egpu-tb5-mode restore`, which brings `05:01.0`, `05:02.0`, `05:03.0`, and the xHCI controller back.

## Planned dynamic automation

The next automation layer is a udev rule + systemd oneshot services monitoring PCI devices under either TB5 slot (`DEVPATH=="*/0000:05:01.0/*"` or `"*/0000:05:03.0/*"`):

- `add` under Slot1 or Slot3 → `egpu-tb5-mode prepare`
- `remove` under Slot1 or Slot3 → `egpu-tb5-mode restore`

`setup.sh` installs the units and rules. The live post-plug repack path in `prepare` should be verified manually for each slot before relying on udev automation. USB-only devices do not trigger Slot1/Slot3; they enumerate through the shared xHCI path.

### Why does dmesg say `limited by 2.5 GT/s PCIe x4 link at 0000:05:03.0`?

That message is informational and comes from the Thunderbolt virtual bridge `05:03.0`, whose `LnkCap`/`LnkSta` report a 2.5 GT/s x4 virtual link. It is not the GPU endpoint link and not the actual tunnel throughput. Check the GPU endpoint instead:

```bash
BDF=$(lspci -Dn | awk '$3=="10de:2c05"{print $1; exit}')
sudo lspci -vv -s "$BDF" | grep -E 'LnkCap:|LnkSta:'
```

Expected: `LnkCap: Speed 32GT/s, Width x16` and `LnkSta: Speed 16GT/s, Width x4` (PCIe Gen4 x4 after downgrade), matching measured TB5 H2D/D2H ~5.2–5.5 GB/s. No fix is needed for that log line.

## Install udev/systemd automation

Version-tracked automation files:

```text
99-egpu-tb5-slot3.rules
99-egpu-tb5-runtime-pm.rules
egpu-tb5-mode-prepare.service
egpu-tb5-mode-restore.service
setup.sh
```

`99-egpu-tb5-slot3.rules` handles PCIe add/remove events under either TB5 slot (`05:01.0` top-left or `05:03.0` bottom-left) and dispatches the prepare/restore oneshot services. `99-egpu-tb5-runtime-pm.rules` re-pins `power/control=on` for the TB5 host path (`00:06.2`, `04:00.0`, `05:00.0`, `06:00.0`) on add/bind/change **only while `/run/egpu-tb5-mode.pinned` exists** — that marker is created by `egpu-tb5-mode prepare` or `pm-policy` while an eGPU is under a TB5 slot, and removed by `restore`/`pm-policy` when the eGPU is absent. When no eGPU is present, `setup.sh`, `pm-policy`, and `restore` keep those devices at `power/control=auto` so the idle TB5 host path does not block s2idle/S0ix.

The service files use `@TB5_MODE@` as a placeholder; `setup.sh` installs a root-owned executable copy of `egpu-tb5-mode` into the `/opt/th5p4` system location, substitutes that installed path into the units, and installs the rules and units into the system udev/systemd directories.

```bash
./setup.sh --dry-run    # show rendered ExecStart paths and install targets
sudo ./setup.sh         # install rule + units, then reload systemd/udev
```

After installation, plugging a PCIe eGPU into either left TB5 slot triggers `egpu-tb5-mode-prepare.service`; removing it triggers `egpu-tb5-mode-restore.service`. The live repack path in `prepare` should be verified manually for each slot before relying on udev automation.

### Uninstall udev/systemd automation

```bash
./setup.sh --uninstall --dry-run   # show what would be removed
sudo ./setup.sh --uninstall        # stop/remove TB5 units, TB5 rules, /opt script
```

Uninstall stops/removes `egpu-tb5-mode-prepare.service` and `egpu-tb5-mode-restore.service`, removes `99-egpu-tb5-slot3.rules`, `99-egpu-tb5-runtime-pm.rules`, and `/opt/th5p4/egpu-tb5-mode`, reloads systemd/udev, and restores `power/control=auto` on the TB5 host devices. `61-mutter-preferred-primary-gpu.rules` is unrelated to TB5 and is always preserved. Repository scripts and source files are not deleted.

## FAQ

### Does `egpu-cycle detach` re-enable the left-side USB ports and restore the 128M window partitioning?

Yes — after the physical unplug/restore completes.

`egpu-cycle detach` unloads NVIDIA, waits for the eGPU BDF to disappear, and calls `egpu-tb5-mode restore` for whichever TB5 slot was prepared. The restore rescans `0000:04:00.0`, re-adding `05:01.0`, `05:02.0`, and `05:03.0`; the xHCI controller (`8086:5782` under `05:02.0`) rebinds to `xhci_hcd`, restoring USB data on both left-side TB5 ports, and the baseline memory layout returns inside the 128M root-port window:

```text
00:06.2  128M:
  05:03.0  80000000-83efffff [63M]
  05:02.0  83f00000-83ffffff [1M]  -> xhci (dynamic BDF)
  05:01.0  84000000-87efffff [63M]
```

Important caveats:

- The restore happens only after the eGPU is physically unplugged; `detach --no-wait` leaves the layout prepared until unplug and `attach`.
- The udev `remove` rule may trigger `egpu-tb5-mode-restore.service` concurrently, so one copy may log a lock warning. Verify final state with:

```bash
sudo ./egpu-tb5-mode status
XHCI=$(lspci -Dn | awk '$3=="8086:5782"{print $1; exit}')
lspci -nnk -s "$XHCI"
nvidia-smi -L
```

Expected: `slot1 present 63M`, `usb bridge present 1M`, `slot3 present 63M`, `xhci_hcd`, and only internal RTX 5070.

### After sleep/s2idle with the dock attached, bottom-left only charges — no USB or TB5 data. What happened?

Observed 2026-12-22: the laptop entered `s2idle` while the TH5P4 dock was attached, never resumed, and drained its battery to ~2% because the dock went to standby and stopped supplying PD. After the next boot, bottom-left (`typec port1`) still negotiated charging, but a USB flash drive and the dock produced no `typec` partner, no USB events, and no TB5 enumeration. Top-left TB5 and TB4 worked, all `05:0x` bridges and xHCI were present and bound, and the Thunderbolt host router reset succeeded. This was not hardware damage and not the PCIe BAR/window layout: it was a stuck **EC / USB-C PD/mux/data-path state** after the failed sleep/battery drain. Normal reboots and removing `thunderbolt.host_reset=0` did not clear it.

Recovery on a ThinkPad T1g/P1 Gen 8: shut down, unplug the AC adapter, dock, and all USB-C devices, press the emergency reset pinhole (cuts the EC and internal battery/CMOS supply), wait for discharge, reconnect only the stock charger, and boot. USB and TB5 should enumerate again; check with `lsusb`, `./egpu-tb5-mode status`, and `nvidia-smi -L`.

The `99-egpu-tb5-runtime-pm.rules` rule (`power/control=on`) is active only while an eGPU is attached (state marker `/run/egpu-tb5-mode.pinned`). Without it the NHI can runtime-suspend, log `failed to reach state TB_PORT_UP` / `lost during suspend, disconnecting`, and drop the eGPU with `Xid 79 GPU has fallen off the bus`. It does **not** control system-wide `s2idle` or the EC PD/mux state; with an eGPU absent the policy restores `auto` so the idle TB5 host path can power down. Avoid leaving the laptop asleep on battery with the dock attached; if this EC PD/mux symptom recurs, try the EC emergency reset before concluding the port is faulty. Once recovered, reinstalling the udev/systemd automation with `sudo ./setup.sh` and rebooting auto-prepares the bottom-left eGPU again.

## Safety notes

- Thunderbolt runtime power management is pinned off for the TB5 host path (`00:06.2`, `04:00.0`, `05:00.0`, `06:00.0`) **only while an eGPU is attached** (`/run/egpu-tb5-mode.pinned` exists); `egpu-tb5-mode prepare`/`pm-policy` pin it, and `restore`/`pm-policy` restore `power/control=auto` when the eGPU is absent. Without the pin the NHI can runtime-suspend, log `failed to reach state TB_PORT_UP` / `lost during suspend, disconnecting`, and drop the eGPU with `Xid 79 GPU has fallen off the bus`. Verify after reboot with `cat /sys/bus/pci/devices/0000:00:06.2/power/control`: expected `auto` with no eGPU attached, `on` while an eGPU is attached (and `/run/egpu-tb5-mode.pinned` present); if it is `on` without the marker or not restored to `auto` after detach, inspect `sudo ./egpu-tb5-mode pm-policy` and `sudo udevadm test /sys/bus/pci/devices/0000:00:06.2`.

- Never remove or rescan a PCI bridge while `nvidia` is bound to the eGPU.
- Do not touch the right-side native TB4 root port `00:07.0` for TB5 port work. Never run `prepare` with eGPUs in both left TB5 slots; only one slot can be repacked at a time.
- `pci=nocrs` is unsafe on this machine; keep it out of kernel args.
- `hpbussize=0x0c` gives clean 12-bus ranges; `0x33` caused a malformed `08:03.0 [bus 3b-39]` range and an extra 2M reservation.
- Keep the known-good fallback: eGPU unplugged, full fresh boot, remove `05:01.0` + `05:02.0`, plug left-bottom.
