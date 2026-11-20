import os, unittest
import p2_model as pm


class TestP2Model(unittest.TestCase):
    def test_matmul_small(self):
        self.assertEqual(pm.matmul_ref([[1, 2], [3, 4]], [[5, 6], [7, 8]]), [[19, 22], [43, 50]])

    def test_rectangular(self):
        A = [[1, -2, 3]]; B = [[4], [5], [6]]
        self.assertEqual(pm.matmul_ref(A, B), [[4 - 10 + 18]])

    def test_cycle_formulas(self):
        e = pm.expected_cycles(4, 4, 4, 0)
        self.assertEqual((e["run"], e["total"], e["macs"]), (10, 13, 64))
        self.assertEqual(pm.expected_cycles(4, 4, 4, 1)["total"], 14)
        b = pm.baseline_cycles(4, 4, 4)
        self.assertEqual((b["run"], b["total"]), (64, 66))

    def test_min_acc_width_is_tight_for_power_of_two_k(self):
        # K = 4, DATA_W = 8: four (-128)*(-128) products = 65536 needs 18 signed bits, 17 overflows
        self.assertEqual(pm.min_acc_w(8, 4), 18)
        worst = 4 * 128 * 128
        self.assertGreater(worst, 2 ** 16 - 1)
        self.assertLessEqual(worst, 2 ** 17 - 1)

    def test_requant_properties(self):
        self.assertEqual(pm.requant(0, 0, False, 8), 0)
        self.assertEqual(pm.requant(1000, 0, False, 8), 127)          # saturates high
        self.assertEqual(pm.requant(-1000, 0, False, 8), -128)        # saturates low
        self.assertEqual(pm.requant(-5, 0, True, 8), 0)               # relu
        self.assertEqual(pm.requant(5, 1, False, 8), 3)               # (5+1)>>1, ties up
        self.assertEqual(pm.requant(-5, 1, False, 8), -2)             # (-5+1)>>1 = -2
        self.assertEqual(pm.requant(2 ** 31 - 1, 31, False, 8), 1)    # (2^31-1 + 2^30) >> 31

    def test_vectors_are_consistent(self):
        for cfg in pm.ENGINE_CONFIGS:
            path = pm.vec_path(cfg)
            if not os.path.exists(path):
                self.skipTest("run python3 reference/p2_model.py first")
            m, n, k, dw, acc, pipe = cfg
            self.assertGreaterEqual(acc, pm.min_acc_w(dw, k))
            for name, A, B, C in pm.read_vectors(path, m, n, k):
                self.assertEqual(C, pm.matmul_ref(A, B), name)
                lo, hi = -(1 << (dw - 1)), (1 << (dw - 1)) - 1
                self.assertTrue(all(lo <= v <= hi for v in pm.flat(A) + pm.flat(B)), name)
                self.assertTrue(all(abs(v) < (1 << (acc - 1)) for v in pm.flat(C)), name)


if __name__ == "__main__":
    unittest.main()
