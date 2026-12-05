# Fixture tools

The scripts that write the shared fixtures and check them. They are part of the contract: a sample
or an expected file is changed by changing its generator here and running the checker, never by
editing the generated file. Nothing here ships in a product, and no product's build or test run
needs it.

Plain Python 3, standard library only (last run with Python 3.14). The checker also needs `jsonschema`, which
[`uv`](https://docs.astral.sh/uv/) fetches for the one run.

## Check everything

From the repository root:

```sh
uv run --quiet --with 'jsonschema[format-nongpl]' python -B shared/fixtures/tools/check_all.py .
```

It prints one line for each failed check, then `N checks passed, M failed`, and exits 1 if anything
failed. It reads the fixtures and `shared/schema/backup.schema.json`; it writes nothing. It builds
three 64 MB buffers in memory, one after the other, to test the size limits.

## Write the fixtures again

From this folder. Each generator overwrites the samples and expected files of its folder and leaves
the hand-written `README.md` and `FORMAT.md` alone. Running one twice gives the same bytes.

```sh
python3 -I -B arc_build.py ../arc
python3 -I -B backup_build.py ../backup
python3 -I -B bookmarks_build.py ../bookmarks-html
python3 -I -B search_build.py ../search-spaces
```

Then run the checker. `-B` keeps Python from leaving a `__pycache__` folder here.

## What is here

| File | What it does |
| --- | --- |
| `arc_build.py` | Writes `../arc`: every Arc sidebar sample and its expected result, the two re-import files and `damaged-too-large.expected.json`. Removes the files of samples that were retired. |
| `arc_lib.py` | Helpers for `arc_build.py`: builds a sidebar document in Arc's shape, builds expected rows, and looks up each row's Arc id in the sample. |
| `arc_ref.py` | A reference reader for the Arc sidebar, written from `../arc/FORMAT.md`. Also holds the address rules the other readers share: `normalise`, `importable`, `strip_credentials`, and the fallback colour palette. |
| `backup_build.py` | Writes `../backup`. |
| `merge_ref.py` | A reference "Import: Merge", written from `shared/schema/README.md`. |
| `bookmarks_build.py` | Writes `../bookmarks-html`: each sample byte for byte (CRLF, tabs and ISO-8859-1 included) and its expected result. |
| `bookmarks_ref.py` | A reference reader for bookmarks files, written from `../bookmarks-html/README.md`. |
| `search_build.py` | Writes `../search-spaces`. |
| `search_ref.py` | A reference reader for `search-spaces` files, written from `../search-spaces/README.md`. |
| `check_all.py` | The checker. |

## How the fixtures are kept honest

Each expected result is **declared by hand** in its generator, next to the sample it belongs to. A
generator never computes an expected result from a sample (the one exception: `arc_build.py` looks
up the `arcId` of each row it declared, so that ids are not typed twice).

Each reference reader is a separate piece of code that sees **only the sample file** and follows the
written rules. The checker runs every sample through its reader and requires the result to equal
the declared one exactly. A wrong expectation, a wrong sample or a rule the prose states badly shows
up as a disagreement.

The checker also verifies what a reader cannot: every sample has an expected file and the reverse;
counts match the rows listed; a folder path names folders listed before it; no Space pins one
address twice; no address carries credentials; every host is a reserved example domain; every Arc,
bookmarks and search-spaces sample is named in its folder's README; a refused sample's name starts
with `damaged-`; an Arc sidebar or a bookmarks file imported twice adds nothing.

Each reference reader can be run on one file, which helps when a product's importer disagrees with
a fixture:

```sh
python3 -I -B arc_ref.py ../arc/simple.json
python3 -I -B bookmarks_ref.py ../bookmarks-html/chrome.html
python3 -I -B search_ref.py ../search-spaces/simple.json
```

The reference readers are a check on the fixtures, not a specification. Where one and its README
disagree, the README and the expected files are right and the reader has a bug.

## Sources

The formats were learned from public sources, named in `../arc/FORMAT.md`,
`../bookmarks-html/README.md` and `../search-spaces/README.md`. No code and no test data were copied
from any of them; everything here was written for this project.
