<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo.svg" width="200" alt="trustmebro">
  </picture>
</p>

<h1 align="center">trustmebro</h1>

<p align="center"><em>the end of "trust me bro."</em></p>

<p align="center">
  <img src="https://img.shields.io/badge/license-MIT-111111?style=flat-square" alt="MIT">
  <img src="https://img.shields.io/badge/dependencies-0-111111?style=flat-square" alt="zero dependencies">
  <img src="https://img.shields.io/badge/node-%E2%89%A518-111111?style=flat-square" alt="node >= 18">
  <img src="https://img.shields.io/badge/runs%20on-mac%20%C2%B7%20linux%20%C2%B7%20windows-111111?style=flat-square" alt="cross-platform">
  <a href="https://github.com/royashbrook/trustmebro/actions/workflows/ci.yml"><img src="https://github.com/royashbrook/trustmebro/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
</p>

<p align="center"><strong>adds verified citation links for your jargon and claims - every link resolves before it goes in, and a check proves your words did not change.</strong></p>

---

you wrote something. maybe it has some jargon in it. maybe it should link out to source code. trustmebro checks over what you wrote and adds links in common-sense places. it's a tool for an agent to use to help refine your post for your reader. instead of just telling you a citation may be needed, trustmebro goes and finds the actual source, checks that it loads, links it inline, and gives you a check (`tmb prove`) that the words on the page are the ones you wrote.

every article is an author saying *trust me bro* to a reader. trustmebro helps the reader actually be able to trust you.

it's an [agent skill](SKILL.md) plus a small zero-dependency node CLI. your agent makes the judgment (which claims need a source, which source backs each); the CLI does the error-prone mechanics (resolve, verify, wrap, prove). you can use trustmebro or tmb for short.

## what it cites

trustmebro makes three kinds of link, in value order. in every one the **words don't change** - only the link markup - and `tmb prove` checks that mechanically, so "it didn't touch my prose" is a passing test when it runs, not a promise. `prove` compares the file against a git commit, so commit the post before you add links (on a brand new, uncommitted file it stops with "not found at HEAD").

**EXPLAIN** - a term a non-specialist reader wouldn't know gets an authoritative explainer:

```diff
- raft keeps the replicas consistent.
+ [raft](https://raft.github.io/) keeps the replicas consistent.
```

**SUBSTANTIATE** - a real tool / library / protocol / stat gets its authoritative page (where a wrong link does the most damage, so trustmebro is conservative here):

```diff
- we store everything in sqlite, one file on disk.
+ we store everything in [sqlite](https://www.sqlite.org/), one file on disk.
```

**SHOW code** (rare) - a claim about code gets a SHA-pinned, line-ranged github permalink that can't rot:

```diff
- the dialect pick lives in one small file.
+ the [dialect pick](https://github.com/royashbrook/sql-spider/blob/c06334e9a88eb9b82193d89cc6387df042c6e9dc/src/core/Dialect.cs#L1-L10) lives in one small file.
```

every link resolves before it goes in (`tmb verify`); a dead one is refused, never faked. (and yes - every link in this README is one trustmebro itself verified.)

## what it tries to do

the goal is plain: make the post better for your reader, and save you some time. it links the meaningful stuff: jargon, claims, the github lines worth pointing at. it'll also 'improve' a weak link you already have: point at a file with no sha or line range and it pins + ranges it on the agent's judgement. you may still want to add some by hand; this just does the obvious passes, and it's all easy to revert.

so trustmebro isn't fully deterministic, and that's by design: the *judgment* (WHICH words deserve a link, and what the right source is) belongs to the agent reading your doc, the way it would belong to any editor, so different agents (or the same one with more context) may pick differently. the *mechanics* are the deterministic half: hand the `tmb` script a phrase and a url and it resolves, wraps, and proves the same way every time. judgment is the agent's; the receipts are the tool's.

## what it definitely does

- **every link resolves, or it gets flagged.** a link is never inserted unless it returns HTTP 200. `verify` and `insert` refuse a dead one and print why; they do not write anything down. recording it is a separate step: `tmb flag <post> <reason>` appends a line to `.tmb-flags.md` in the root of the post's git repo. that file sits next to your posts, so gitignore it if you don't want it committed and published.
- **it's checkable, not vibes.** `prove` + `lint` are mechanical gates with exit codes. a "trustmebro-passed" post is one a machine verified, not one an agent said was fine.
- **zero dependencies.** one node file, stdlib only. needs `node` (>=18); `git` for `prove`, `flag`, `sweep` and the code permalinks (`verify`, `links`, `insert` and `lint` work without it). `preflight` asks the GitHub CLI `gh` whether a repo is private; without `gh` it prints `visibility: unknown` and no warning, and `permalink` never checks, so don't cite a private repo. written to run on macOS, Linux, and Windows; the test suite runs on Linux and macOS only.
- **markdown or html.** point it at a post, a doc, a readme, an article - `.md` or `.html`. insert writes a `[markdown](link)` or an `<a href>` to match the file, and it skips code regions in both (fenced ```` ``` ```` / `` `inline` `` for markdown, `<pre>` / `<code>` for html). it only wraps a whole word (`ast` never matches inside `last`), and it leaves alone existing links, bare urls, html tags and their attributes, the text of `<title>` / `<style>` / `<script>`, and yaml or toml frontmatter. one limit: the whole-word check reads one run of text at a time, so a word that markup splits in two can still match on a piece of it (`ast` matches the `ast` in `l<em>ast</em>`). look at the diff when a term is short.

## what it doesn't do

- **it never rewrites your prose.** `tmb prove` reduces the doc to its reader-visible text and asserts it's the same as before - only link markup may change. two things count as link markup: where a link points, and a link's visible text when that text is itself a url (so a url shown as text can be corrected along with its href). that also means `prove` passes when an existing link is repointed or removed, not only when one is added, so still read the diff. images are content: adding, removing or swapping one fails. every attribute of an html link is markup too, so a changed `title` (the tooltip) passes. an html link whose opening tag can't be read, such as one with a quote that never closes, is compared exactly as written.
- **it doesn't fact-check.** trustmebro adds + verifies *links*; whether a claim is *true* is the reader's call, made from the source - not trustmebro's.
- **the suggestions aren't the tool.** an agent driving trustmebro might also propose other edits (a rewrite, a missing section); that's the agent's doing - the `tmb` script itself only ever touches link markup. the one case where it changes text you can see: `tmb lint --fix` rewrites a link whose visible text is a url that differs from its href, so the text shows the url the link really goes to. it does that only when the label is plain text; a label that also holds an image or another tag is left as written and reported for you to fix by hand.

## install

easiest way is just to tell your ai agent of choice you want to use this skill, and point it at this repo. you can generally ask it to install it or just use it in that session on something if you want. in my testing, it's fine either way.

if you want more details though...

```sh
node --version && git --version   # deps: node >=18 + git. nothing to npm install. missing one? see AGENTS.md.
git clone https://github.com/royashbrook/trustmebro
chmod +x trustmebro/trustmebro
# then link the script into a directory that is on your PATH (the clone ships a `tmb` symlink too):
ln -s "$PWD/trustmebro/trustmebro" ~/.local/bin/trustmebro
ln -s "$PWD/trustmebro/trustmebro" ~/.local/bin/tmb
# or put the whole clone (script + SKILL.md) in your agent's skills dir
```

run it as `trustmebro` or the short alias `tmb` - same tool. if the `tmb` symlink doesn't survive your clone, `alias tmb=trustmebro` does the same in a unix shell. on windows the steps above don't apply (no `chmod`, and cmd / PowerShell won't run a `#!` script by name): use the npm install below, which creates both commands, or run `node trustmebro\trustmebro <cmd>` from the clone.

or skip the clone and run the CLI straight from npm: `npx @royashbrook/trustmebro <cmd>` (or `npm i -g @royashbrook/trustmebro` for the `trustmebro` + `tmb` commands). the npm package holds the script plus [SKILL.md](SKILL.md) and AGENTS.md, but installing it does not register the skill with an agent; for that, clone the repo where your agent loads skills. for an agent that loads tools over MCP there is also a hosted [MCP endpoint](https://royashbrook.com/trustmebro) (JSON-RPC over POST; its code is not in this repo).

**Claude Code** (auto-loads as a skill): `git clone https://github.com/royashbrook/trustmebro ~/.claude/skills/trustmebro`
**any other agent:** see [AGENTS.md](AGENTS.md). then point it at [SKILL.md](SKILL.md) - that's the whole playbook.

## the helper

the agent decides *what* to cite; the script does the mechanics. the command is `trustmebro` (or `tmb` for short):

```sh
tmb verify <url> | tmb verify -    # resolves? HTTP code + dead-vs-gated hint + redirect (batch: parallel, one text line per url; add --json for JSONL)
tmb links <file>                   # every link url (md / html / refs / autolinks / bare), images excluded. html: any attribute ending in href, so a data-href url is listed too
tmb insert <file> <phrase> <url>   # safe add: verify url + wrap the FIRST whole-word match in prose (skips code, existing links, urls)
tmb prove <file> [ref]             # assert ONLY link markup changed vs ref (default HEAD) - fails on any prose edit; the file must be committed at ref
tmb lint <file>                    # catch the half-fix: visible text is a url that differs from its href (--fix syncs it)
tmb flag <post> <reason...>        # record a dead link / dubious claim to .tmb-flags.md (nothing else writes that file)
tmb check <post> [base]            # optional one-shot: verify all links + prove + lint -> PASS/ISSUES
tmb sweep <repo-dir> <base>        # prove + lint over every changed .md / .html - backstop for a batch run
tmb preflight / permalink          # (code mode) repo state / a SHA-pinned, range-validated github permalink
```

full doctrine + the judgment calls (what a *technical generalist* reader needs explained, the laundering trap, flag-don't-fabricate) live in [SKILL.md](SKILL.md).

## FAQ

**how well does this work?**
pretty well? i guess it is subjective as it depends on your ai agent. in my experience, it saves time and finds a decent amount of jargon using frontier models.

**does it check whether my claims are true?**
no. it adds *verified links*, not verified facts. a link can resolve and still be the wrong source - that judgment stays with you (and the agent). trustmebro makes a post easier for a reader to *verify*, it does not fact-check it for them - that's the job, not a gap.

**will it touch my writing?**
no, and it proves it. `tmb prove` fails if anything but link markup changed, measured against the last commit of the post (so commit before you add links). the one exception you opt into is `tmb lint --fix`, described above.

**dependencies?**
node always; git for `prove`, `flag`, `sweep` and code permalinks; `gh` only if you want `preflight` to tell you a repo is private. that's it. no npm install, no lockfile, [one file](https://github.com/royashbrook/trustmebro/blob/main/trustmebro) you can read in one sitting.

## license

[MIT](LICENSE). cite the source, not the license.
