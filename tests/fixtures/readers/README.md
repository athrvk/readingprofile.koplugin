# Made-up reading histories

Export files (JSON Lines, format 1) of readers who don't exist, made by `tools/simreader.lua`. The header of each file holds the true speed; for `bilingual`, which has English and Hindi books in turn, it also holds one speed per language. Never edit them by hand: `tests/logic/simreader.lua` runs the commands below and compares every byte. After a change to the tool, run them again from the repository folder.

```sh
luajit tools/simreader.lua --reader steady --books 2 --days 4 --seed 1 --out tests/fixtures/readers/steady.jsonl
luajit tools/simreader.lua --reader distracted --books 2 --days 4 --seed 1 --out tests/fixtures/readers/distracted.jsonl
luajit tools/simreader.lua --reader weekend --books 2 --days 2 --seed 2 --out tests/fixtures/readers/weekend.jsonl
luajit tools/simreader.lua --reader speeding --books 2 --days 4 --seed 1 --out tests/fixtures/readers/speeding.jsonl
luajit tools/simreader.lua --reader sleepy --books 2 --days 4 --seed 1 --out tests/fixtures/readers/sleepy.jsonl
luajit tools/simreader.lua --reader bilingual --books 3 --days 3 --seed 1 --out tests/fixtures/readers/bilingual.jsonl
```
