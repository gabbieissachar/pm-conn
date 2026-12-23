# The Tasks board

A page of the reader that shows open items and questions for each supervising agent session, read from the files the Firstmate agent setup keeps. Without that setup it has nothing to show.

It is off unless the reader runs with `CONN_READER_BOARD=1`, and it only reads. Each write has its own switch, also off:

| Switch | What it allows |
|---|---|
| `CONN_READER_BOARD_MARKS=1` | Say that a reply belongs, or does not belong, to a task |
| `CONN_READER_BOARD_ANSWER=1` | Record an answer to a question |
| `CONN_READER_BOARD_REVIEW=1` | Move, delay or follow up an item |
| `CONN_READER_BOARD_SEND=1` | Send a message to the session from its card |

The board runs the setup's own commands for a write and never edits its files. On the phone it needs `CONN_READER_BOARD_TAILNET=1` as well, and there it only reads.

`homes.py` finds the agent homes; `~/.config/conn-transcript-reader/board.json` can name others (its shape is in the head of `homes.py`). Tests: `python3 -I -m unittest discover -s setup/transcript-reader/board/tests`.
