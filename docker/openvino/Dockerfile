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