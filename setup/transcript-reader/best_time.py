"""How long a piece of work takes, for tests that bound it: the shortest of up to three readings.

A small hosted Mac can lose over a second in the middle of a reading, and the process's CPU clock counts that second too. What is slow by itself is slow
every time, so only the shortest reading says something about the code. It stops at the first reading under `limit`.
"""

import time


def best_time(work, limit, clock=time.process_time, tries=3):
    best = None
    for _ in range(tries):
        started = clock()
        work()
        took = clock() - started
        best = took if best is None else min(best, took)
        if best < limit:
            break
    return best
