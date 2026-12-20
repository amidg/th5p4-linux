# th5p4-linux
Scripts that allow seamless workflow on TH5p4 dock on linux

## egpu-cycle

Safe software detach/attach helper for ThinkPad T1g Gen 8 + TH5P4 + RTX 5070 Ti on the dedicated right-side TB4 port.

```bash
sudo /var/home/dmitrii/Projects/th5p4-linux/egpu-cycle detach          # unload NVIDIA, wait for TB4 unplug, auto-restore internal RTX 5070
sudo /var/home/dmitrii/Projects/th5p4-linux/egpu-cycle detach --no-wait # return immediately after unload; run attach later
sudo /var/home/dmitrii/Projects/th5p4-linux/egpu-cycle attach          # restore GPU(s), services and CDI
sudo /var/home/dmitrii/Projects/th5p4-linux/egpu-cycle cycle           # detach then attach with cable connected
```

Do not run `nvidia-smi`, `nvtop`, or `egpu-cycle status` while detached: opening `/dev/nvidiactl` autoloads the NVIDIA modules.
