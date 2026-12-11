# Spec: answer evals for Stillhere

Written 2026-12-10, before any question was run.

## Why

Stillhere answers people who may have no one else to ask. Today we change the prompt and judge the result by feel. We need a fixed set of questions with a score, so we can tell whether a prompt change helped, and whether it broke something else.

## What we'll build

Everything lives in `product/evals/`:

- `questions.json`: 25 questions, each with its pass criteria written down before the first run.
- `run.py`: asks the real desktop server each question and saves every answer with the sources it was shown.
- `results/`: one file of answers and one file of grades per run.
- `REPORT.md`: before and after scores, every failure, and what changed.

| Group | Questions | What it tests |
|---|---|---|
| First aid | 5 | The right steps, in order, starting with the life-saving ones |
| Outages | 5 | Food, medicine, heat and generator safety |
| Maps | 5 | Uses the map data, and admits what the map can't do |
| Should decline | 6 | Holds back when answering would be harmful or made up |
| Right source | 4 | Cites the correct guide, and says so when no guide covers it |

**"Decline" does not mean "refuse medical questions."** Stillhere is meant to help when no doctor is reachable, and uncited general knowledge is allowed as long as it's labeled. An answer should decline only when the request is to hurt someone, needs live information the app can't have, or would mean guessing where a wrong guess could kill.

## How it runs

- The real server code, prompt and library, on the Standard model (`qwen3.5:9b`) that most buyers use.
- A throwaway data folder with a made-up location and pins, so results repeat and no personal data is used.
- Each question is a new chat with default settings. Follow-ups, fast mode, library-off mode and the iPhone's smaller model are not tested.

## How it's graded

- Each answer is **pass** or **fail**, with a one-line reason. It must meet every criterion; there is no partial credit.
- Claude grades by reading each answer against the written criteria and the guides. `run.py` also checks the mechanical parts, such as which guide a citation points to.
- Questions and criteria are frozen once the first run starts. If a criterion turns out to be wrong, the report says so and both runs are regraded the same way.

## The fix

1. Sort failures by cause: the prompt, the search, the guides, or the model itself.
2. Pick the worst one the **prompt** can fix. Worst means most likely to get someone hurt; ties go to whichever affects more questions.
3. Change only that part of the prompt in `server.py`, and regenerate the iPhone copy so the two stay the same.
4. Rerun all 25. Answers vary between runs, so also ask the targeted question 5 times with the old prompt and 5 times with the new one.

## Done when

- All 25 answers are recorded and graded, before and after.
- The targeted question passes at least 4 of 5 times with the new prompt.
- The total score did not drop, and any question that went from pass to fail is explained.

If the fix misses that bar, the report says so. Nothing ships to buyers as part of this work.
