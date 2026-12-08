# CHESS for the Acorn System 5

A complete chess program for the Acorn System 5 (6502 @ 1 MHz) with the teletext VDU, written for **BeebAsm**
and built around the hardware addresses found in IMADOS 1.41.

![preview](CHESS_preview.png)

*(The picture is a simulated rendering of the 40x24 teletext screen, not a photograph of real hardware.)*

## Files

| File | Purpose |
|------|---------|
| `CHESS.asm` | The complete source (single file, BeebAsm syntax) |
| `CHESS.bin` | Pre-built binary, 11 721 bytes, load address `&2C00`, execution address `&2C00` |

## Build and run

```
beebasm -i CHESS.asm -do CHESS.ssd -v        ; builds the file CHESS into a disc image
Use the py tool from Tools to convert in a System5 compatible .ssd.
ssdTool [link](https://github.com/JoopIdema/Acorn-System5-Emulator/blob/main/Tools/bbc_ssd_to_system5.py)
```

Put the file `CHESS` on a floppy (load = exec = `&2C00`) and start it with

```
*RUN CHESS
```

`Q` returns to the IMADOS prompt (the stack is restored, the screen is cleared).

## Playing

* Type a move as **coordinates + RETURN**, e.g. `e2e4`. Castling is the king move (`e1g1`), en passant is the pawn move (`e5d6`).
* Promotion: add a letter, e.g. `e7e8n` (`q r b n`, or the Dutch `d t l p`). Without a letter you get a queen.
* DEL corrects, ESC clears the input.

| Key | Action |
|-----|--------|
| `N` | New game (asks for confirmation) |
| `U` or `Z` | Take back your last move and the reply |
| `?` | Hint: shows the move the computer would play for you |
| `L` | Change level (1-6) |
| `T` | Switch language English / Dutch |
| `S` | Sound on/off |
| `Q` | Quit (asks for confirmation) |
| any key while the computer thinks | The computer plays the best move found so far |

The start screen lets you choose language, level, colour (white/black) and sound with the keys `1`-`4`; RETURN starts the game.
The last move is highlighted in red. The board is turned round when you play black.

## Levels

The search is iterative deepening with a depth cap and a time limit. Times are measured on a cycle counting
simulation of a 1 MHz 6502 on middle game positions (the opening book answers instantly).

| Level | Depth cap | Time limit | Typical thinking time |
|-------|-----------|-----------:|-----------------------|
| 1 | 2 plies | 20 s | 1 - 2 s |
| 2 | 3 plies | 30 s | 2 - 10 s |
| 3 | 4 plies | 60 s | 10 - 60 s |
| 4 | 5 plies | 120 s | 35 - 120 s |
| 5 | 6 plies | 240 s | 90 - 240 s |
| 6 | 8 plies | 600 s | up to 10 minutes |

All levels add a quiescence search (captures), so the stated depth is the *minimum* distance the program looks ahead.
The levels are the tables `lv_depth`, `lv_tlo` and `lv_thi` at the end of the user interface code; change them as you like.
Speed is about 250-300 nodes per second.

## Hardware assumptions (all taken from IMADOS 1.41, check them on the real machine)

| Item | Address / value |
|------|-----------------|
| Screen memory | `&0400`, 40 x 24 bytes, direct writes |
| 6845 CRTC | `&0800` / `&0801` (cursor registers 14, 15 and cursor style, register 10) |
| Keyboard | `&0E21`, bit 7 = 1 means no key, bits 0-6 ASCII |
| SID 6581 | `&0C60`, 1 MHz clock |
| 100 Hz clock | `&0292` (little endian centiseconds, maintained by the IMADOS IRQ routine) |
| OSWRCH | `&FFF4`, used only to clear the screen at start and end |

* **Teletext control codes** are written as `$80 + code` (like Mode 7 on the BBC). If you see no colours or strange
  characters, change `TT = $80` at the top of the source to `TT = 0`.
* **Colours**: dark squares black, light squares blue, white pieces white, black pieces yellow, last move red.
  They are the constants `BG_*`, `WPIECE`, `BPIECE` at the top of the source.
* The program never calls the operating system while playing; it uses only zero page `&00-&8F`, the stack and RAM
  `&2C00-&9400`, so IMADOS' workspace (`&2000-&27FF`) and zero page `&A0-&FF` are not touched.

## Memory map

| Range | Use |
|-------|-----|
| `&2C00-&59C9` | Program, tables, messages, opening book |
| `&6000-&60FF` | 0x88 board and piece lists (`&6100-&617F`: slot of each square) |
| `&6200-&71FF` | Evaluation tables (material + piece-square values per piece and square) |
| `&7200-&752F` | Per-ply search arrays |
| `&7600-&8E7F` | Move lists |
| `&8F00-&93FF` | Game history (up to 248 plies) |

## How it works

* **Board**: 0x88 board with piece lists, incremental material + piece-square evaluation (separate king tables for
  the middlegame and the endgame, mop-up evaluation to drive a lone king to the edge).
* **Search**: negamax alpha-beta, iterative deepening, check extension, null-move pruning (R = 2), killer moves,
  MVV-LVA ordering, staged move generation (captures first, quiet moves only when needed), quiescence search with
  delta pruning and recapture-only search after the first quiescence ply.
* **Rules**: castling, en passant, promotion (the computer always promotes to a queen; you may underpromote),
  check, checkmate, stalemate, fifty-move rule, threefold repetition (16 bit position hash), insufficient material.
  The computer avoids repeating a position when it is better, and accepts a repetition when it is worse.
* **Opening book**: 20 lines of 16 plies (Ruy Lopez, Italian, Scotch, Petroff, Sicilian, French, Caro-Kann, QGD, Slav,
  Nimzo-Indian, King's Indian, Reti, English, Scandinavian, Pirc, Vienna, London ...). When several lines fit the game,
  one is chosen at random from the 100 Hz clock.
* **Sound**: short SID tones for moves, illegal input, check and end of game.

## Verification done

The program could not be run on a real System 5 or assembled with the real BeebAsm here, so it was checked with a
BeebAsm-subset assembler and a 6502 simulator that counts cycles (the same source text is used for both):

* Move generation, make/unmake and legality: perft equal to the published values for the standard test positions
  (start position to depth 4, "Kiwipete", positions 3-6), and perft 1 and 2 equal to *python-chess* on 9 602 random
  positions (castling, en passant, promotion, pins and checks included; underpromotions excluded by design).
* Search: mate in 1 and mate in 2 are found, hanging pieces are won, abort by time or key leaves the board intact
  (60 random positions), no illegal moves in 400+ self-play plies, depth 3 beats depth 1.
* User interface: scripted keyboard sessions in the simulator (setup screen, English/Dutch, white/black, illegal input,
  undo, hint, new game, quit with stack restore, mate and stalemate messages, draw by repetition).

## Known limitations

* The computer never underpromotes and has no draw offers or resignation.
* Insufficient material only recognises K vs K and K + one minor piece vs K.
* The repetition check inside the search only looks at the position after the computer's own move.
* The program has been checked against the IMADOS source, not on the real VDU/keyboard/SID; the first run on the
  hardware is the real test (see the hardware assumptions above).

