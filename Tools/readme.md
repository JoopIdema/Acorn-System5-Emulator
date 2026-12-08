# bbc_ssd_to_system5.py
## Convert a standard BBC Micro Acorn DFS .ssd image to Acorn System DFS.

The data sectors are copied unchanged. Only catalogue fields that differ are
normalised:
  * all catalogue entries are moved to directory ' ' (space)
  * the catalogue cycle number is cleared
  * bits 16 and 17 of load and execution addresses are cleared

Usage:
    python3 bbc_ssd_to_system5.py input.ssd output.ssd
    python3 bbc_ssd_to_system5.py --force input.ssd output.ssd
