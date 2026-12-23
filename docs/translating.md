# Translating

You don't need to program. A translation is one text file, `l10n/<code>.po`, with every English text and yours below it. The code is KOReader's: `de`, `fr`, `pt_BR`, `zh_CN`, `it_IT` … Edit it with [Poedit](https://poedit.net) or any text editor that saves UTF-8.

## Correct something

Find the text in the file, change the `msgstr`, and send the file or a pull request. One wrong word is worth it.

## Add a language

1. `luajit tools/make_pot.lua --new xx > l10n/xx.po` makes an empty file. Without LuaJIT: open `l10n/readingprofile.pot` in Poedit and choose "Create new translation".
2. Translate. You can stop at any time: what is missing stays English.
3. `luajit tools/make_pot.lua --check xx` names what can't be used, with its line.

## Try it

Copy the file into the folder `l10n` of the plugin on your device, `koreader/plugins/readingprofile.koplugin/l10n/`. Set KOReader to that language and restart it. A mistake in the file can't break the plugin: the text concerned stays English.

## What to know

- **Tone:** calm, short and plain. No praise, no urging, no exclamation marks. Address the reader as KOReader does in your language, and avoid forms that say whether the reader is a man or a woman.
- **Length:** up to a third longer than the English is fine. Much longer sentences may be left out on a small screen.
- **`{names}` stand for values.** Keep each one; move it wherever your language needs it. The note above a text says what it means and gives an example.
- **`{name:kind}` says in which form.** You may choose another kind of the same family:
  - Lengths of time: `length_for` ("I read for …"), `length_about` ("about …"). Their words are texts of their own, marked `for how long` and `about`.
  - Titles: `title` (the subject), `object` ("you finished …"), `of`, `with`, `in`. This matters when there is no title and it says "this book".
  - `{title:start}` begins a sentence and has no quotation marks.
  - Days: `on_weekday` "on Monday", `start_weekday` "On Monday", `weekday` "Monday".
- **Plural forms:** fill in all of them. The rule stands at the top of the file; don't change it. A form that is only for 1 may leave the number out ("one day"). A form that is also for 21 or 0 must keep it.
- **`msgctxt`** tells apart two uses of the same English word.
- **A sentence has to be complete.** If the word for "minutes" is missing, every sentence with minutes stays English. So translate lengths, months and weekdays first.
- **`|` in Chinese and Japanese headlines** says where a line may end: `まめな|夜のふくろう`. It isn't shown. The line breaks there only if it has to; a part that is wider than the screen breaks anywhere. Only for the texts whose note begins with "Headline" or "What kind of reader", and for the words inside sentences; `--check` names the others. Korean needs no mark: its lines end at spaces.
- **The 12-hour clock** has a text for each part of the day, so you can write "9 Uhr abends" or 晚上 9 点. Midnight and noon are texts of their own.
- Use normal spaces, also before ":", "?", "»" and "%" in French: they never begin a line. The plugin keeps a number and its unit on one line by itself.
