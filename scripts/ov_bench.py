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
