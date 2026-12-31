#!/usr/bin/env python3
"""Packs the weights of "Beat This!" for the Rust core.

    python3 scripts/build_beat_model.py small0.ckpt \
        rust_backend/crates/core/models/beat_this_small0.bin

The checkpoint is the "small0" one that https://github.com/CPJKU/beat_this
publishes under the MIT license. `native_beat_model.rs` reads the result: every
matrix as a scale for each row and signed bytes, everything else as 32-bit
floats, all little-endian and in the order of [pack]. Batch norms are folded
into what comes before them.
"""

import argparse
import hashlib

import numpy as np

MAGIC = b"BT01"
EPSILON = 1e-5


def pack(weights):
    """Yields each tensor, in the order they are read."""

    def attention(name):
        yield weights[f"{name}.norm.gamma"]
        yield weights[f"{name}.to_qkv.weight"]
        yield weights[f"{name}.to_gates.weight"]
        yield weights[f"{name}.to_gates.bias"]
        yield weights[f"{name}.to_out.0.weight"]

    def feed_forward(name):
        yield weights[f"{name}.net.0.gamma"]
        for layer in (1, 4):
            yield weights[f"{name}.net.{layer}.weight"]
            yield weights[f"{name}.net.{layer}.bias"]

    def norm(name):
        scale = weights[f"{name}.weight"] / np.sqrt(
            weights[f"{name}.running_var"] + EPSILON
        )
        shift = weights[f"{name}.bias"] - weights[f"{name}.running_mean"] * scale
        return scale, shift

    def convolution(name, after):
        scale, shift = norm(after)
        # Outputs by bands, frames and channels, as the patches are laid out.
        kernel = weights[f"{name}.weight"].transpose(0, 2, 3, 1)
        yield kernel.reshape(len(kernel), -1) * scale[:, None]
        yield shift

    yield from norm("frontend.stem.bn1d")
    yield from convolution("frontend.stem.conv2d", "frontend.stem.bn2d")
    for block in range(3):
        name = f"frontend.blocks.{block}"
        for axis in "FT":
            yield from attention(f"{name}.partial.attn{axis}")
            yield from feed_forward(f"{name}.partial.ff{axis}")
        yield from convolution(f"{name}.conv2d", f"{name}.norm")
    linear = weights["frontend.linear.weight"]
    # From channels and bands to bands and channels.
    yield linear.reshape(len(linear), 256, 4).transpose(0, 2, 1).reshape(
        len(linear), -1
    )
    yield weights["frontend.linear.bias"]
    for layer in range(6):
        yield from attention(f"transformer_blocks.layers.{layer}.0")
        yield from feed_forward(f"transformer_blocks.layers.{layer}.1")
    yield weights["transformer_blocks.norm.gamma"]
    yield weights["task_heads.beat_downbeat_lin.weight"]
    yield weights["task_heads.beat_downbeat_lin.bias"]


def encode(tensor):
    if tensor.ndim == 1:
        return tensor.astype("<f4").tobytes()
    scale = np.abs(tensor).max(axis=1) / 127
    scale[scale == 0] = 1
    rounded = np.rint(tensor / scale[:, None]).astype("i1")
    return scale.astype("<f4").tobytes() + rounded.tobytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("checkpoint")
    parser.add_argument("output")
    arguments = parser.parse_args()

    import torch

    checkpoint = torch.load(
        arguments.checkpoint, map_location="cpu", weights_only=True
    )
    weights = {
        name.removeprefix("model."): tensor.double().numpy()
        for name, tensor in checkpoint["state_dict"].items()
    }
    data = MAGIC + b"".join(encode(tensor) for tensor in pack(weights))
    with open(arguments.output, "wb") as file:
        file.write(data)
    print(f"{len(data)} bytes, SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
