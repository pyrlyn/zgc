"""Compare the focused GC stress fixture using fixed locally built binaries."""
import argparse
import json
import os
import random
import subprocess
import time

BINARIES = ("./background-base", "./background-hybrid", "./background-bulk", "./background-adaptive")


def parse_values(text: str) -> dict[str, int]:
    values = {}
    for token in text.split():
        key, sep, value = token.partition("=")
        if sep and key and value:
            try:
                values[key] = int(value)
            except ValueError:
                continue
    return values


def compare(variants, rounds, output):
    rng = random.Random(20261230)
    samples = []
    for r in range(rounds):
        order = list(variants)
        rng.shuffle(order)
        checks = {}
        for v, binary in order:
            if binary not in BINARIES:
                raise ValueError("expected a fixed background fixture")
            start = time.monotonic_ns()
            proc = subprocess.run(
                [binary], env={**os.environ, "ZGC_THREADS": "4", "ZGC_DEBUG": "1", "ZGC_STATS": "1"},
                capture_output=True, text=True, check=True, timeout=120,
            )
            wall = time.monotonic_ns() - start
            values = parse_values(proc.stdout + "\n" + proc.stderr)
            if values["ids"] != values["freed"] or values["bad"] or values["fails"]:
                raise RuntimeError("incorrect reclamation")
            if v in ("hybrid", "bulk") and not (values["background_batches"] > 0 and values["background_workers"] > 1):
                raise RuntimeError("parallel background path inactive")
            if v == "adaptive" and not values["policy_serial_detections"] > 0:
                raise RuntimeError("adaptive serial decision absent")
            checks[v] = (values["ids"], values["freed"], values["reclaimed"])
            samples.append({**values, "variant": v, "round": r, "wall_ns": wall,
                            "stdout": proc.stdout, "stderr": proc.stderr})
            output.seek(0)
            json.dump(samples, output, indent=2)
            output.truncate()
            output.flush()
            print(r, v, values["background_total_ns"], values.get("background_batches"), flush=True)
        if len(set(checks.values())) != 1:
            raise RuntimeError("checksum mismatch")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("forced", "adaptive"))
    parser.add_argument("--rounds", type=int, default=7)
    args = parser.parse_args()
    if not 1 <= args.rounds <= 30:
        parser.error("rounds must be in 1..30")
    base = ("base", "./background-base")
    bulk = ("bulk", "./background-bulk")
    if args.mode == "forced":
        with open("background-forced.json", "x", encoding="utf-8") as output:
            compare([base, ("hybrid", "./background-hybrid"), bulk], args.rounds, output)
    else:
        with open("background-adaptive.json", "x", encoding="utf-8") as output:
            compare([base, bulk, ("adaptive", "./background-adaptive")], args.rounds, output)


if __name__ == "__main__":
    main()
