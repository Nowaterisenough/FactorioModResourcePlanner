# Balancer blueprint source

The mining outlet and wagon distribution stages select straight-through blueprints from [Raynquist’s Fall 2025 collection](https://github.com/raynquist/balancer/blob/df56730dbfca1a96d683ab1e030d11f5cec33ebd/blueprints/balancer_book.txt). The complete unmodified book is pinned at `tests/fixtures/balancers/raynquist_fall_2025.txt`. The importer checks its SHA-256 before regenerating `mpp/balancer_matrix.lua`.

The matrix includes the regular, TU, lane-balancing and lower-tier inline variants with up to 32 inputs and outputs. Rotation and translation preserve both halves of each splitter, underground pairs, filters and priorities. Runtime selects by exact port count, footprint, and underground reach. At equal area it prefers the author's TU variant. The two elementary 1→2 and 2→1 connections use a single vanilla splitter. The 32→32 blueprint uses 32×27 tiles including its belt ends and requires an underground reach of 9 tiles. All other sizes have a footprint limit of 830 tiles.

The outlet attaches to the blueprint's original output belts. Where possible an incoming route supplies the original first row up to the bend. Unoccupied tiles inside the core stay reserved against accidental side-loading. Loading stations can join matching original modules with station transport belts.

Regenerate the matrix with `python3 scripts/import_balancer_matrix.py`. Run `python3 scripts/check_release.py` for the offline regressions; install `requirements_dev.txt` in that Python environment. `scripts/test_balancer_matrix.py --factorio <binary> --save <save-with-player-1>` verifies physical construction, ports, tunnel pairing, filter round-trips and flow against Factorio in an isolated mod directory.
