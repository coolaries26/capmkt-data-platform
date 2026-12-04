## Appendix D: Optional experiment: OpenVINO on the Intel UHD 620 (time-box: 2 hours, after L10)

**Read this first.** This is a side-quest, not part of the data-ops skill set the interview feedback asked for (Docker, Kubernetes, AWS, Snowflake). Do it only after L10, and stop at the gate below if it does not work. Reasons to be realistic:

- **The UHD 620 is an older integrated GPU (Intel Gen9.5).** GPU access inside WSL2 goes through the `/dev/dxg` device, and Intel's compute drivers
  mainly target newer graphics (Arc, Xe, recent Core generations) there. As far as I know, Gen9 support in WSL2 is not guaranteed and
  Intel's current compute runtime has moved older generations to a legacy branch. I cannot test your machine, so treat support as unknown until
  the gate passes.
- **Gains would be small anyway.** The pipeline you are building is I/O and SQL bound. An 8th-gen laptop CPU runs OpenVINO well on its own.
- **A kind cluster cannot use it.** Kubernetes GPU scheduling needs a device plugin and a real device node; kind nodes are containers inside
  WSL2, and the Intel plugin expects `/dev/dri` while WSL2 exposes `/dev/dxg`.

### D.1 Feasibility gate (15 minutes). If it fails, stop.

```bash
ls -l /dev/dxg                              # must exist (GPU paravirtualisation is on)
    crw-rw-rw- 1 root root 10, 258 Nov 29 23:15 /dev/dxg
ls /usr/lib/wsl/lib | head                  # WSL GPU user-space libraries
    libd3d12.so
    libd3d12core.so
    libdxcore.so
sudo apt install -y clinfo && clinfo -l     # any OpenCL platform with an Intel device?
    Reading package lists... Done
    Building dependency tree... Done
    Reading state information... Done
    clinfo is already the newest version (3.0.21.02.21-1).
    0 upgraded, 0 newly installed, 0 to remove and 6 not upgraded.
    Platform #0: Intel(R) OpenCL Graphics
     `-- Device #0: Intel(R) Graphics [0x3ea0]

uv venv /tmp/ov --python 3.11 && source /tmp/ov/bin/activate
uv pip install openvino
python -c "from openvino import Core; print(Core().available_devices)"
    ['CPU', 'GPU']
deactivate
```

| Result | Meaning |
| ------ | ------- |
| `['CPU']` only | The GPU plugin cannot see your iGPU in WSL2. **Stop.** Use the CPU device, which is fully supported and fine for this project |
| `['CPU', 'GPU']` | Continue to D.2 |

Keep your Windows Intel graphics driver up to date before concluding it does not work, then rerun the gate once.

### D.2 If the gate passes: run it in plain Docker (not kind)

The container needs three things: the Intel OpenCL runtime installed inside it, the WSL GPU device `/dev/dxg`, and the WSL GPU
libraries from `/usr/lib/wsl`. This image is **separate from the pipeline image**, so it may use a different Python version.

**Step 0: record what works on the host** (so the container can match it):

```bash
ls -l /dev/dxg /dev/dri 2>&1 | head                        # /dev/dxg must exist
    crw-rw-rw- 1 root root 10, 258 Nov 29 23:15 /dev/dxg

    /dev/dri:
    total 0
    crw-rw---- 1 root video  226,   0 Nov 29 23:15 card0
    crw-rw---- 1 root render 226, 128 Nov 29 23:15 renderD128

ls /usr/lib/wsl/lib | head                                 # WSL GPU libraries
    libd3d12.so
    libd3d12core.so
    libdxcore.so

dpkg -l | grep -i -E 'intel-opencl|libigc|intel-igc|libigdgmm|level-zero|ocl-icd' | awk '{print $2, $3}'
    intel-igc-cm 1.0.220-803.141~22.04
    intel-level-zero-gpu 1.3.27642.69-803.145~22.04
    intel-opencl-icd 23.43.27642.69-803.145~22.04
    level-zero 1.14.0-803.123~22.04
    libigc1 1.0.15468.47-803.141~22.04
    libigdgmm12:amd64 22.3.15-803.121~22.04
    ocl-icd-libopencl1:amd64 2.2.14-3

cat /etc/OpenCL/vendors/*.icd                              # which OpenCL driver is registered
    /usr/lib/x86_64-linux-gnu/intel-opencl/libigdrcl.so
```

Save the package list in `docs/lab/openvino.md`. If the container later shows no GPU, these versions and their source (Ubuntu archive or Intel's apt repository) are what
to match.

**Step 1: create the files.**

`scripts/ov_bench.py` (builds a small model in memory, so nothing needs to be downloaded):

```python
"""Compare OpenVINO CPU vs GPU on a small MLP built in memory."""

import os
import time

import numpy as np
import openvino as ov

try:
    from openvino import opset13 as ops
except ImportError:  # older OpenVINO releases
    from openvino.runtime import opset13 as ops

BATCH, WIDTH, LAYERS, ITERS = 64, 1024, 4, 100


def build_model() -> ov.Model:
    rng = np.random.default_rng(0)
    x = ops.parameter([BATCH, WIDTH], dtype=np.float32, name="x")
    y = x
    for _ in range(LAYERS):
        w = ops.constant(
            (rng.standard_normal((WIDTH, WIDTH)) * 0.03).astype(np.float32)
        )
        y = ops.relu(ops.matmul(y, w, False, False))
    return ov.Model([y], [x], "mlp")


def bench(core: ov.Core, model: ov.Model, device: str, data: np.ndarray):
    t0 = time.perf_counter()
    compiled = core.compile_model(model, device, {"PERFORMANCE_HINT": "LATENCY"})
    compile_s = time.perf_counter() - t0
    req = compiled.create_infer_request()
    for _ in range(10):  # warm-up
        req.infer(data)
    times = []
    for _ in range(ITERS):
        t = time.perf_counter()
        req.infer(data)
        times.append((time.perf_counter() - t) * 1000)
    out = req.get_output_tensor(0).data.copy()
    return compile_s, float(np.median(times)), float(np.percentile(times, 95)), out


def main() -> None:
    core = ov.Core()
    cache = os.environ.get("OV_CACHE_DIR")
    if cache:
        core.set_property(
            {"CACHE_DIR": cache}
        )  # GPU kernels compile once, then load from cache
    print("OpenVINO", ov.get_version())
    print("devices:", core.available_devices)
    model = build_model()
    data = np.random.default_rng(1).standard_normal((BATCH, WIDTH)).astype(np.float32)
    results = {}
    for device in ("CPU", "GPU"):
        if device not in core.available_devices:
            print(f"{device}: not available")
            continue
        name = core.get_property(device, "FULL_DEVICE_NAME")
        compile_s, p50, p95, out = bench(core, model, device, data)
        results[device] = out
        print(
            f"{device:3} | {name} | compile {compile_s:6.2f}s | p50 {p50:7.2f} ms | p95 {p95:7.2f} ms"
        )
    if len(results) == 2:
        diff = float(
            np.max(np.abs(results["CPU"] - results["GPU"]))
            / (np.max(np.abs(results["CPU"])) + 1e-9)
        )
        print(
            f"max relative difference CPU vs GPU: {diff:.4f} (GPU may compute in FP16, so a few 1e-3 to 1e-2 is normal)"
        )


if __name__ == "__main__":
    main()
```

`docker/openvino/Dockerfile`:

```dockerfile
# syntax=docker/dockerfile:1
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates python3 python3-venv clinfo ocl-icd-libopencl1 intel-opencl-icd \
 && rm -rf /var/lib/apt/lists/*

RUN python3 -m venv /opt/venv && /opt/venv/bin/pip install --no-cache-dir openvino numpy

# WSL exposes the GPU user-space libraries here; they are mounted at run time, not baked in
ENV PATH="/opt/venv/bin:$PATH" \
    LD_LIBRARY_PATH="/usr/lib/wsl/lib" \
    PYTHONUNBUFFERED=1
WORKDIR /app
COPY scripts/ov_bench.py /app/ov_bench.py
CMD ["python", "ov_bench.py"]
```

**Step 2: build** (from the repo root, so the build context contains `scripts/`):

```bash
docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .
docker images capmkt-openvino
  i Info →   U  In Use
IMAGE                 ID             DISK USAGE   CONTENT SIZE   EXTRA
capmkt-openvino:dev   856d4c39a58f        918MB          222MB
```

**Step 3: test in four steps.** Each step proves one more layer; stop at the first failure and use the table below.

```bash
RUN="docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl capmkt-openvino:dev"

$RUN ls -l /dev/dxg                                  # 1. the device is visible inside the container
$RUN clinfo -l                                       # 2. OpenCL sees "Intel(R) Graphics [0x3ea0]"
$RUN python -c "from openvino import Core; print(Core().available_devices)"    # 3. ['CPU', 'GPU']
$RUN                                                 # 4. the benchmark (default command)
    OpenVINO 2026.5.0-23836-f36b4c17f38-releases/2026/5
    devices: ['CPU', 'GPU']
    CPU | Intel(R) Core(TM) i5-8365U CPU @ 1.60GHz | compile   0.04s | p50    4.02 ms | p95    6.91 ms
    GPU | Intel(R) Graphics [0x3ea0] (iGPU) | compile   3.05s | p50    1.97 ms | p95    2.79 ms
    max relative difference CPU vs GPU: 0.0032 (GPU may compute in FP16, so a few 1e-3 to 1e-2 is normal)

```

The first GPU run can take a while, because OpenVINO compiles GPU kernels. To make later runs fast, keep a cache in a volume:

```bash
docker volume create ov-cache
docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev
```
---
```
    OpenVINO 2026.5.0-23836-f36b4c17f38-releases/2026/5
    devices: ['CPU', 'GPU']
    CPU | Intel(R) Core(TM) i5-8365U CPU @ 1.60GHz | compile   0.05s | p50    3.68 ms | p95    4.74 ms
    Non default env value for CACHE_DIR = /cache
    Non default env value for CACHE_DIR = /cache
    Non default env value for CACHE_DIR = /cache
    GPU | Intel(R) Graphics [0x3ea0] (iGPU) | compile   3.34s | p50    1.89 ms | p95    2.15 ms
    max relative difference CPU vs GPU: 0.0032 (GPU may compute in FP16, so a few 1e-3 to 1e-2 is normal)
```
Expect output like `CPU | Intel(R) Core(TM) ... | compile ... | p50 ... ms` and the same for `GPU | Intel(R) UHD Graphics ...`. Do not
assume the GPU wins: for small models on a UHD 620 the CPU is often as fast or faster. Record whichever you measure.

| Symptom in the container | Cause and fix |
| ------------------------ | ------------- |
| Step 1: `No such file or directory` | The `--device /dev/dxg` flag is missing, or `/dev/dxg` is absent on the host (update WSL: `wsl --update`, then `wsl --shutdown`) |
| Step 2: `clinfo` lists no platforms | The Intel OpenCL runtime inside the image does not match what works on the host. Compare `dpkg -l` output from Step 0 with `docker run --rm capmkt-openvino:dev dpkg -l \| grep -i intel`, and install the same package source and versions in the Dockerfile |
| Step 2 works, step 3 shows only `['CPU']` | `LD_LIBRARY_PATH` or the `/usr/lib/wsl` mount is missing: confirm both are in the command. Try `-e OCL_ICD_VENDORS=/etc/OpenCL/vendors` |
| Permission errors opening `/dev/dxg` | Check `ls -l /dev/dxg` on the host. As a test only, add `--privileged` to confirm it is a permissions issue, then remove it |
| Benchmark crashes or hangs on first GPU run | Kernel compilation is slow, not stuck: wait a few minutes once, then use the cache volume. If it still fails, rerun with only `CPU` to confirm the rest works |
| GPU result differs from CPU by more than about `0.05` | Check the difference is not in the first iteration only; the GPU runs in lower precision by default, so small differences are normal, large ones are not |

**Step 4: add shortcuts and record results.**

Makefile (TAB-indented):

```make
ov-build:
	docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .

ov-run:
	docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev
```

The same thing as an optional compose service, in the `services:` section (and `ov-cache: {}` under the top-level `volumes:`), so it never starts with the main stack:

```yaml
  openvino:
    image: capmkt-openvino:dev
    profiles: ["gpu"]
    devices:
      - /dev/dxg:/dev/dxg
    volumes:
      - /usr/lib/wsl:/usr/lib/wsl:ro
      - ov-cache:/cache
    environment:
      OV_CACHE_DIR: /cache
```

Run it with `docker compose --profile gpu run --rm openvino`. Then write `docs/lab/openvino.md` with: the Step 0 package list, the output of Step 3,
the benchmark table (CPU vs GPU: compile time, p50, p95, relative difference), and two sentences on what you conclude. A measured result,
including "the CPU was faster", is more credible in an interview than a claim that the GPU is better.

### D.3 What is worth showing in a data-ops portfolio

- **CPU inference as a Kubernetes batch job.** Package a small OpenVINO model (for example sentiment or embeddings over corporate-announcement text)
  as an image, and run it as a Job or CronJob in your kind cluster exactly like the ingest job. It demonstrates containerised ML batch work without any GPU dependency.
- **The GPU request as a documented design note.** On a real cluster, a pod asks for a GPU through a device-plugin resource
  (for example `gpu.intel.com/i915: 1` with the Intel GPU device plugin, or `nvidia.com/gpu: 1` with NVIDIA's). Write that as a short section in
  `docs/architecture.md` and say plainly that you did not run it on kind, which is the honest and interview-safe way to present it.
