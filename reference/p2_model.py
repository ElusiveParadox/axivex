#!/usr/bin/env python3
"""AXIVEX Phase II golden model, vector generator and closed-form timing formulas.

Independent of the RTL and of the Digital Twin: matrices are multiplied with the
textbook triple loop on Python integers, quantisation is plain integer arithmetic.

Vector file (one job per line): name A[M*K] B[K*N] C[M*N]   (signed decimal, row-major)
Configuration tuple: (M, N, K, DATA_W, ACC_W, PIPE)
"""
import argparse
import os
import random
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))

# Engine configurations exercised by `make test-p2-engine` (M, N, K, DATA_W, ACC_W, PIPE)
ENGINE_CONFIGS = [
    (1, 1, 1, 8, 32, 0),
    (2, 2, 2, 8, 32, 0),
    (3, 3, 3, 8, 32, 0),
    (4, 4, 4, 8, 32, 0),     # == Phase I geometry
    (4, 4, 4, 8, 32, 1),     # registered scheduler
    (2, 3, 5, 8, 32, 0),     # non-square, K > M, N
    (5, 2, 3, 8, 32, 1),     # non-square, M > N
    (3, 4, 7, 12, 32, 0),    # odd K, wider operands
    (4, 4, 4, 8, 18, 0),     # ACC_W at the minimum 2*DATA_W + ceil(log2 K)
    (4, 4, 8, 8, 19, 1),     # K = 8, minimum ACC_W
    (3, 3, 3, 4, 10, 1),     # DATA_W = 4, minimum ACC_W
    (4, 4, 4, 16, 40, 0),    # DATA_W = 16 (needs > 32-bit expected values)
    (6, 6, 6, 8, 32, 0),
    (8, 8, 8, 8, 32, 1),
]


def clog2(v):
    return max(0, (v - 1).bit_length())


def min_acc_w(data_w, k):
    """Conservative accumulator width enforced by the RTL: 2*DATA_W + ceil(log2 K)."""
    return 2 * data_w + clog2(k)


def matmul_ref(A, B):
    m, kd, n = len(A), len(A[0]), len(B[0])
    C = [[0] * n for _ in range(m)]
    for i in range(m):
        for j in range(n):
            for k in range(kd):
                C[i][j] += int(A[i][k]) * int(B[k][j])
    return C


def flat(X):
    return [v for r in X for v in r]


def mat(vals, rows, cols):
    return [list(vals[r * cols:(r + 1) * cols]) for r in range(rows)]


def expected_cycles(m, n, k, pipe):
    """Closed-form cycle counts of the systolic engine (start-high cycle = 0)."""
    run = k + m + n - 2 + pipe
    return dict(run=run, retire=1, total=1 + 1 + run + 1, macs=m * n * k)


def baseline_cycles(m, n, k):
    """Sequential single-MAC engine: CLEAR + one MAC per cycle + DONE index."""
    return dict(run=m * n * k, total=1 + 1 + m * n * k, macs=m * n * k)


def requant(x, shift, relu, out_w):
    """Reference for axivex2_quant: round-half-up, optional ReLU, saturate."""
    r = (x + ((1 << (shift - 1)) if shift else 0)) >> shift   # python >> is an arithmetic floor
    if relu and r < 0:
        r = 0
    return max(-(1 << (out_w - 1)), min((1 << (out_w - 1)) - 1, r))


def directed(m, n, k, dw):
    lo, hi = -(1 << (dw - 1)), (1 << (dw - 1)) - 1

    def const(r, c, v):
        return [[v] * c for _ in range(r)]

    def eye(r, c):
        return [[1 if i == j else 0 for j in range(c)] for i in range(r)]

    def seq(r, c, s=1):
        return [[(((i * c + j) * s) % (hi - 1)) + 1 for j in range(c)] for i in range(r)]

    def alt(r, c, a, b):
        return [[a if (i + j) % 2 == 0 else b for j in range(c)] for i in range(r)]

    imp_a = const(m, k, 0); imp_a[m - 1][k - 1] = hi
    imp_b = const(k, n, 0); imp_b[k - 1][n - 1] = lo
    first_a = const(m, k, 0); first_a[0][0] = lo
    first_b = const(k, n, 0); first_b[0][0] = lo
    cases = [
        ("zero_x_seq", const(m, k, 0), seq(k, n)),
        ("seq_x_zero", seq(m, k), const(k, n, 0)),
        ("eye_x_seq", eye(m, k), seq(k, n)),
        ("seq_x_eye", seq(m, k), eye(k, n)),
        ("all_ones", const(m, k, 1), const(k, n, 1)),
        ("minus_one", const(m, k, -1), const(k, n, -1)),
        ("seq_x_seq", seq(m, k), seq(k, n, 3)),
        ("max_x_max", const(m, k, hi), const(k, n, hi)),
        ("min_x_min", const(m, k, lo), const(k, n, lo)),
        ("min_x_max", const(m, k, lo), const(k, n, hi)),
        ("max_x_min", const(m, k, hi), const(k, n, lo)),
        ("alternating", alt(m, k, hi, lo), alt(k, n, lo, hi)),
        ("impulse_last", imp_a, imp_b),
        ("impulse_first", first_a, first_b),
    ]
    return cases


def random_cases(m, n, k, dw, seed, count):
    lo, hi = -(1 << (dw - 1)), (1 << (dw - 1)) - 1
    rng = random.Random(seed)
    out = []
    for t in range(count):
        A = [[rng.randint(lo, hi) for _ in range(k)] for _ in range(m)]
        B = [[rng.randint(lo, hi) for _ in range(n)] for _ in range(k)]
        out.append((f"rand_s{seed}_{t:03d}", A, B))
    return out


def write_vectors(path, cases):
    with open(path, "w") as f:
        for name, A, B in cases:
            C = matmul_ref(A, B)
            f.write(name + " " + " ".join(str(v) for v in flat(A) + flat(B) + flat(C)) + "\n")


def read_vectors(path, m, n, k):
    out = []
    with open(path) as f:
        for line in f:
            t = line.split()
            if not t:
                continue
            v = [int(x) for x in t[1:]]
            assert len(v) == m * k + k * n + m * n, f"bad line {t[0]}"
            out.append((t[0], mat(v[:m * k], m, k), mat(v[m * k:m * k + k * n], k, n), mat(v[m * k + k * n:], m, n)))
    return out


def cfg_tag(cfg):
    m, n, k, dw, acc, pipe = cfg
    return f"M{m}_N{n}_K{k}_D{dw}_A{acc}_P{pipe}"


def vec_path(cfg, root=ROOT):
    return os.path.join(root, "test_vectors", "p2", cfg_tag(cfg) + ".txt")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--seed", type=int, default=20261121)
    ap.add_argument("--count", type=int, default=64)
    args = ap.parse_args()
    os.makedirs(os.path.join(ROOT, "test_vectors", "p2"), exist_ok=True)
    for cfg in ENGINE_CONFIGS:
        m, n, k, dw, acc, pipe = cfg
        assert acc >= min_acc_w(dw, k), cfg
        cases = directed(m, n, k, dw) + random_cases(m, n, k, dw, args.seed, args.count)
        write_vectors(vec_path(cfg), cases)
        print(f"{cfg_tag(cfg)}: {len(cases)} vectors")


if __name__ == "__main__":
    sys.exit(main())
