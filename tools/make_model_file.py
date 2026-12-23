#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Turns plain arrays into a model file (docs/contracts.md, "Model files").

    python3 tools/make_model_file.py --model NAME --weights-version N --licence SPDX
        [--tensors weights.npz | weights.json] [--params params.json]
        [--languages en,de | "*"] [--credit TEXT]... [--int8 all | NAME,...]
        [--bytes NAME,...] [--feature-version N] [--created YYYY-MM-DD] [--force] OUT.rpmodel

weights.json   { "c1_weight": [[...], ...], ... }: lists within lists
weights.npz    as numpy.savez writes it. numpy isn't needed. Pickled arrays are refused
params.json    { "first_speed_wpm": 240, ... }

A dot in a tensor's name becomes _, so names from PyTorch ("c1.weight") work.
--int8 stores the named tensors, or all with two or more dimensions, as whole
numbers from -127 to 127 and one scale: a quarter of the size, a little less exact.
--bytes stores whole numbers from -127 to 127 as they are, such as the letters of a list of words.

The same input always gives the same bytes. Needs nothing but Python 3.
"""

import argparse
import array
import ast
import hashlib
import json
import math
import os
import re
import struct
import sys
import zipfile

MAX_FILE = 4 * 1024 * 1024
MAX_HEADER = 64 * 1024
MAX_PARAMS, MAX_TENSORS, MAX_NUMBERS = 256, 64, 1_000_000


def refuse(text):
    sys.exit("make_model_file: " + text)


def flatten(value, name):
    """Lists within lists -> (shape, numbers), row by row."""
    if not isinstance(value, list):
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            refuse(name + " holds something that is no number")
        return [], [value]
    if not value:
        refuse(name + " holds an empty list")
    parts = [flatten(item, name) for item in value]
    if any(shape != parts[0][0] for shape, _ in parts):
        refuse(name + " has rows of different lengths")
    return [len(value)] + parts[0][0], [number for _, numbers in parts for number in numbers]


def read_npy(raw, name):
    """One array of an .npz file: (shape, numbers)."""
    if raw[:6] != b"\x93NUMPY":
        refuse(name + " is no numpy array")
    if raw[6] == 1:
        start, size = 10, struct.unpack("<H", raw[8:10])[0]
    else:
        start, size = 12, struct.unpack("<I", raw[8:12])[0]
    head = ast.literal_eval(raw[start:start + size].decode("latin-1"))
    kind = {"f2": "e", "f4": "f", "f8": "d", "i1": "b", "i2": "h", "i4": "i", "i8": "q"}.get(head["descr"][1:])
    if not kind or head["descr"][0] not in "<|":
        refuse(name + " has numbers of a kind that isn't supported: " + str(head["descr"]))
    if head["fortran_order"] and len(head["shape"]) > 1:
        refuse(name + " is stored column by column; save numpy.ascontiguousarray of it")
    shape = list(head["shape"])
    return shape, list(struct.unpack("<%d%s" % (math.prod(shape), kind), raw[start + size:]))


def read_tensors(path):
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as npz:
            return {n[:-4]: read_npy(npz.read(n), n) for n in npz.namelist() if n.endswith(".npy")}
    with open(path, encoding="utf-8") as file:
        return {name: flatten(value, name) for name, value in json.load(file).items()}


def pack(name, numbers, as_int8):
    """(bytes, what the header says about them)"""
    if not all(math.isfinite(n) for n in numbers):
        refuse(name + " holds NaN or an infinite number")
    if as_int8:
        scale = max(abs(n) for n in numbers) / 127 or 1.0
        if scale < 1e-300:
            refuse(name + " is too small for int8")
        whole = array.array("b", (max(-127, min(127, round(n / scale))) for n in numbers))
        return whole.tobytes(), {"dtype": "i8", "scale": scale}
    try:
        return struct.pack("<%df" % len(numbers), *numbers), {"dtype": "f32"}
    except OverflowError:
        refuse(name + " holds a number too large for float32")


def pack_bytes(name, numbers):
    if any(n != int(n) or abs(n) > 127 for n in numbers):
        refuse(name + " holds something that is no whole number from -127 to 127")
    return array.array("b", (int(n) for n in numbers)).tobytes(), {"dtype": "i8", "scale": 1}


def is_name(name, longest):
    return len(name) <= longest and re.fullmatch("[a-z][a-z0-9_]*", name)


def feature_version():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "readingprofile_textstats.lua")
    with open(path, encoding="utf-8") as file:
        return int(re.search(r"FEATURE_VERSION\s*=\s*(\d+)", file.read()).group(1))


def build(args):
    if not is_name(args.model, 32):
        refuse("--model must be the NAME of a model")
    if not 1 <= args.weights_version < 2 ** 53:
        refuse("--weights-version must be a whole number from 1")
    languages = args.languages.split(",")
    if languages != ["*"] and not all(re.fullmatch("[a-z]{2,3}", lang) for lang in languages):
        refuse('--languages must be codes such as en,de or "*"')

    params = {}
    if args.params:
        with open(args.params, encoding="utf-8") as file:
            params = json.load(file)
    if not isinstance(params, dict) or len(params) > MAX_PARAMS:
        refuse("the params must be one object with at most %d names" % MAX_PARAMS)
    for name, value in params.items():
        is_number = isinstance(value, (int, float)) and not isinstance(value, bool)
        if not is_name(name, 64) or not is_number or not math.isfinite(value):
            refuse("param " + name + " needs a plain name and a finite number")

    tensors, blobs, numbers = [], [], 0
    found = read_tensors(args.tensors) if args.tensors else {}
    all_int8 = args.int8 == "all"
    int8 = set() if all_int8 or not args.int8 else set(args.int8.replace(".", "_").split(","))
    names = {name.replace(".", "_"): name for name in found}
    as_bytes = set(args.bytes.replace(".", "_").split(",")) if args.bytes else set()
    if len(names) != len(found) or not int8 | as_bytes <= set(names):
        refuse("two tensors with one name, or --int8 or --bytes names one that isn't there")
    for name in sorted(names):
        shape, values = found[names[name]]
        if not is_name(name, 64):
            refuse("tensor " + name + ": a name has only a-z, 0-9 and _")
        if not 1 <= len(shape) <= 4 or 0 in shape:
            refuse("tensor " + name + " must have 1 to 4 dimensions, none of them empty")
        if name in as_bytes:
            blob, about = pack_bytes(name, values)
        else:
            blob, about = pack(name, values, name in int8 or all_int8 and len(shape) > 1)
        tensors.append({"name": name, "shape": shape, **about})
        blobs.append(blob)
        numbers += len(values)
    if len(tensors) > MAX_TENSORS or numbers > MAX_NUMBERS:
        refuse("too many tensors or numbers")

    header = {"format": 1, "model": args.model, "weights_version": args.weights_version,
              "feature_version": args.feature_version or feature_version(), "languages": languages,
              "credits": args.credit, "licence": args.licence, "params": params, "tensors": tensors}
    if args.created:
        header["created"] = args.created
    line = json.dumps(header, ensure_ascii=False, allow_nan=False, sort_keys=True, separators=(",", ":")).encode()
    if len(line) > MAX_HEADER:
        refuse("the header is too long")
    body = line + b"\n" + b"".join(blobs)
    checksum = hashlib.sha256(body).hexdigest()
    data = b"RPMODEL 1 " + checksum.encode() + b"\n" + body
    if len(data) > MAX_FILE:
        refuse("the file would be larger than %d bytes" % MAX_FILE)
    return data, len(tensors), numbers, checksum


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("out")
    parser.add_argument("--model", required=True)
    parser.add_argument("--weights-version", type=int, required=True)
    parser.add_argument("--licence", required=True)
    parser.add_argument("--tensors")
    parser.add_argument("--params")
    parser.add_argument("--languages", default="*")
    parser.add_argument("--credit", action="append", default=[])
    parser.add_argument("--int8")
    parser.add_argument("--bytes")
    parser.add_argument("--feature-version", type=int)
    parser.add_argument("--created")
    parser.add_argument("--force", action="store_true", help="write over a file that is there")
    args = parser.parse_args()
    data, tensors, numbers, checksum = build(args)
    # A weights version is never used again for other content, so an old file is worth a second thought.
    if os.path.exists(args.out) and not args.force:
        refuse("there is a file with that name already; --force writes over it")
    with open(args.out, "wb") as file:
        file.write(data)
    print("%d bytes, %d tensors with %d numbers, sha256 %s" % (len(data), tensors, numbers, checksum))


if __name__ == "__main__":
    main()
