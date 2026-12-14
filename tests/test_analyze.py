import unittest
from analyze import cluster


def pair(a, b, overlap, relation="same-angle-candidate"):
    return dict(a=a, b=b, overlap=overlap, center_shift=1-overlap, relation=relation)


class GroupingTests(unittest.TestCase):
    def test_no_transitive_neighbor_chaining(self):
        self.assertEqual(cluster(3, [pair(0, 1, .95), pair(1, 2, .89)]),
                         [[0, 1], [2]])

    def test_unordered_uneven_groups(self):
        pairs = [pair(0, 3, .95), pair(0, 5, .94), pair(3, 5, .93),
                 pair(1, 4, .96), pair(1, 0, .52, "panorama-overlap")]
        self.assertEqual(cluster(6, pairs), [[0, 3, 5], [1, 4], [2]])

    def test_no_match_keeps_all_sources(self):
        self.assertEqual(cluster(3, []), [[0], [1], [2]])


if __name__ == "__main__":
    unittest.main()
