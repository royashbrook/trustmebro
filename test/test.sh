#!/usr/bin/env bash
# trustmebro test harness , offline (a throwaway fixture git repo). the tests that use the real network
# are guarded and skip when it is down; the rest run against a stubbed fetch (test/stub-fetch.js).
# needs bash, git, node and perl. exits nonzero on any failure.
set -uo pipefail
TMB="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)/trustmebro"
STUB="$(dirname "$TMB")/test/stub-fetch.js"
# tmbs = the tool with fetch stubbed: ok.test is 200, dead.test is 404, moved.test redirects, down.test never answers
tmbs() { NODE_OPTIONS="--require \"$STUB\"" "$TMB" "$@"; }
fails=0
ok()  { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; fails=$((fails+1)); }

# fixture: a 5-line file, a github-looking origin, one commit, and a simulated remote-tracking ref
# (refs/remotes/origin/main) so HEAD reads as "pushed" without a real network remote.
fix="$(mktemp -d)"; trap 'rm -rf "$fix"' EXIT
git -C "$fix" init -q
git -C "$fix" config user.email t@t; git -C "$fix" config user.name t
git -C "$fix" remote add origin git@github.com:acme/widget.git
printf 'a\nb\nc\nd\ne\n' > "$fix/src.txt"
git -C "$fix" add src.txt; git -C "$fix" commit -qm init
git -C "$fix" update-ref refs/remotes/origin/main HEAD     # simulate "pushed"
sha="$(git -C "$fix" rev-parse HEAD)"

echo "# trustmebro test on $(uname -s 2>/dev/null)"

# 1. permalink, line range, git@ remote, pushed HEAD
got="$("$TMB" permalink "$fix" src.txt 2 4 2>/dev/null)"
exp="https://github.com/acme/widget/blob/$sha/src.txt#L2-L4"
[ "$got" = "$exp" ] && ok "permalink (range, git@ remote)" || bad "permalink range got: $got"

# 2. single-line form, https remote
git -C "$fix" remote set-url origin https://github.com/acme/widget.git
got="$("$TMB" permalink "$fix" src.txt 3 2>/dev/null)"
exp="https://github.com/acme/widget/blob/$sha/src.txt#L3"
[ "$got" = "$exp" ] && ok "permalink (single line, https remote)" || bad "permalink single got: $got"

# 3. out-of-range line errors (nonzero), emits nothing
out="$("$TMB" permalink "$fix" src.txt 99 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink rejects out-of-range line" || bad "permalink should reject line 99 (out='$out' rc=$rc)"

# 4. missing file errors
out="$("$TMB" permalink "$fix" nope.txt 1 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink rejects missing file" || bad "permalink should reject missing file"

# 5. non-github remote errors
git -C "$fix" remote set-url origin https://gitlab.com/acme/widget.git
out="$("$TMB" permalink "$fix" src.txt 1 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink rejects non-github remote" || bad "permalink should reject non-github remote"
git -C "$fix" remote set-url origin https://github.com/acme/widget.git

# 6. UNPUSHED HEAD: add a commit so HEAD is ahead of origin/main -> permalink must refuse (the bug the dogfood found)
printf 'f\n' >> "$fix/src.txt"; git -C "$fix" add src.txt; git -C "$fix" commit -qm second
out="$("$TMB" permalink "$fix" src.txt 1 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink refuses unpushed HEAD" || bad "permalink should refuse unpushed HEAD (out='$out' rc=$rc)"

# 7. --ref pins to the pushed sha, validates lines AT that ref (src.txt had 5 lines at origin/main)
got="$("$TMB" permalink "$fix" src.txt 2 4 --ref origin/main 2>/dev/null)"
exp="https://github.com/acme/widget/blob/$sha/src.txt#L2-L4"
[ "$got" = "$exp" ] && ok "permalink --ref pins to pushed sha" || bad "permalink --ref got: $got"

# 8. --ref still range-validates at that ref (line 6 exists at HEAD but NOT at origin/main's 5-line version)
out="$("$TMB" permalink "$fix" src.txt 6 --ref origin/main 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink --ref validates range at the ref" || bad "permalink --ref should reject line 6 at origin/main"

# 9. preflight reports unpushed HEAD
pf="$("$TMB" preflight "$fix" 2>/dev/null)"
printf '%s' "$pf" | grep -qE 'pushed: +no' && ok "preflight flags unpushed HEAD" || bad "preflight should say pushed: no"
printf '%s' "$pf" | grep -qE 'slug: +acme/widget' && ok "preflight reports slug" || bad "preflight should report slug"

# 10. verify: 200 passes, 404 fails (network; guarded so offline runs still pass)
if curl -fsS -o /dev/null --max-time 8 https://example.com 2>/dev/null; then
  "$TMB" verify https://example.com >/dev/null 2>&1 && ok "verify 200" || bad "verify should pass on example.com"
  "$TMB" verify https://example.com/definitely-not-a-real-page-9f3a2b >/dev/null 2>&1 && bad "verify should fail on 404" || ok "verify rejects 404"
  printf '%s\n' https://example.com | "$TMB" verify - >/dev/null 2>&1 && ok "batch verify passes when all 200" || bad "batch verify should pass on all-200"
  printf '%s\n%s\n' https://example.com https://example.com/definitely-not-a-real-page-9f3a2b | "$TMB" verify - >/dev/null 2>&1 && bad "batch verify should fail if any url fails" || ok "batch verify fails if any url fails"
else
  ok "verify (skipped, offline)"
fi

# 11. links: extract markdown-link urls, paren-safe (the parens-in-url extraction bug from the adversarial review)
md="$fix/links.md"; printf '[a](https://example.com/x) and [b](https://en.wikipedia.org/wiki/Cache_(computing)) done\n' > "$md"
lk="$("$TMB" links "$md" 2>/dev/null)"
printf '%s' "$lk" | grep -qx 'https://example.com/x' && ok "links: plain url" || bad "links: plain url"
printf '%s' "$lk" | grep -qx 'https://en.wikipedia.org/wiki/Cache_(computing)' && ok "links: paren url kept whole" || bad "links: paren url truncated (got: $lk)"
# html anchors too (the README-badge blind spot)
printf '<a href="https://ex.com/badge"><img src="x.svg"></a> and [m](https://md.example/y)\n' > "$md"
lk2="$("$TMB" links "$md" 2>/dev/null)"
printf '%s' "$lk2" | grep -qx 'https://ex.com/badge' && ok "links: html href extracted" || bad "links: html href missed (got: $lk2)"
printf '%s' "$lk2" | grep -qx 'https://md.example/y' && ok "links: md + html together" || bad "links: md+html (got: $lk2)"
rm -f "$md" 2>/dev/null

# 12. prove: the mechanical prose-integrity gate (the corpus run's blocking failure was a self-certified prose edit)
pf="$fix/post.md"
printf 'the cat sat on the [mat](https://old.example/x) near the door.\n' > "$pf"
git -C "$fix" add post.md; git -C "$fix" commit -qm post
# (a) url-only fix -> visible text identical -> passes
perl -i -pe 's#https://old.example/x#https://new.example/y#' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && ok "prove passes on url-only fix" || bad "prove url-only fix should pass"
# (b) add a new link around an existing word -> still markup-only -> passes
perl -i -pe 's/\bdoor\b/[door](https:\/\/example.com\/door)/' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && ok "prove passes when a link is added" || bad "prove add-link should pass"
# (c) a prose word change -> FAILS
perl -i -pe 's/\bcat\b/dog/' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && bad "prove should FAIL on prose change" || ok "prove fails on prose change"
# (d) a link-TEXT change is a prose change -> FAILS
git -C "$fix" checkout -q post.md
perl -i -pe 's/\[mat\]/[rug]/' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && bad "prove should FAIL on link-text change" || ok "prove fails on link-text change"
# (e) a CRLF flip (whole-file whitespace churn) -> FAILS
git -C "$fix" checkout -q post.md
perl -i -pe 's/\n/\r\n/' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && bad "prove should FAIL on CRLF churn" || ok "prove fails on line-ending churn"
git -C "$fix" checkout -q post.md
# (f) url-as-text half-fix repair: href AND visible-url text both changed -> passes (urls tokenized)
printf 'see <a href="https://old.example/x">https://old.example/x</a> ok.\n' > "$pf"
git -C "$fix" add post.md; git -C "$fix" commit -qm post3
perl -i -pe 's#https://old.example/x#https://new.example/y#g' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && ok "prove passes on url-as-text fix (href+text)" || bad "prove should pass when only urls changed"
git -C "$fix" checkout -q post.md
# (g) a BARE url is reader-visible text: repointing it is a prose change -> FAILS (not tokenized away)
printf 'download the installer from https://old.example/x and run it.\n' > "$pf"
git -C "$fix" add post.md; git -C "$fix" commit -qm postbare
perl -i -pe 's#https://old.example/x#https://new.example/y#' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && bad "prove should FAIL on a bare-url change (reader-visible)" || ok "prove fails on a bare-url text change"
git -C "$fix" checkout -q post.md
# (h) an angle-bracket autolink is reader-visible too -> FAILS
printf 'see <https://old.example/x> for details.\n' > "$pf"
git -C "$fix" add post.md; git -C "$fix" commit -qm postauto
perl -i -pe 's#https://old.example/x#https://new.example/y#' "$pf"
"$TMB" prove "$pf" >/dev/null 2>&1 && bad "prove should FAIL on an autolink change" || ok "prove fails on an autolink change"
git -C "$fix" checkout -q post.md
# links: a bare url wrapped in parens is still extracted (so check can't certify a paren-wrapped dead link)
pb="$fix/parenurl.md"; printf 'details in the post (https://example.com/p) here.\n' > "$pb"
"$TMB" links "$pb" | grep -qx 'https://example.com/p' && ok "links: paren-wrapped bare url extracted" || bad "links: paren-wrapped bare url missed"
rm -f "$pb"

# 13. lint: the half-fix (visible text is a url that differs from href)
lf="$fix/lint.md"
printf 'a [https://old.example/x](https://new.example/y) and [label](https://ok.example/z).\n' > "$lf"
"$TMB" lint "$lf" >/dev/null 2>&1 && bad "lint should FAIL on a url-text != href" || ok "lint flags markdown half-fix"
printf 'b <a href="https://new.example/y">https://old.example/x</a> here.\n' > "$lf"
"$TMB" lint "$lf" >/dev/null 2>&1 && bad "lint should FAIL on html half-fix" || ok "lint flags html half-fix"
printf 'c [label](https://ok.example/z) and [https://same.example/q](https://same.example/q).\n' > "$lf"
"$TMB" lint "$lf" >/dev/null 2>&1 && ok "lint clean when text!=url or text==href" || bad "lint should pass (descriptive text + matching url-text)"
rm -f "$lf"

# 14. flag: appends a durable line to .tmb-flags.md at the repo root
ff="$fix/flagme.md"; printf 'x\n' > "$ff"; git -C "$fix" add flagme.md; git -C "$fix" commit -qm flagme
"$TMB" flag "$ff" "dead pre-existing link foo.example" >/dev/null 2>&1
{ [ -f "$fix/.tmb-flags.md" ] && grep -q 'dead pre-existing link foo.example' "$fix/.tmb-flags.md"; } && ok "flag appends to .tmb-flags.md" || bad "flag should append to .tmb-flags.md"
rm -f "$ff" "$fix/.tmb-flags.md"

# 15. v3.7 fixes , single-quote href, image exclusion, permalink bounds + line count
mm="$fix/v37.md"
printf '%s\n' "<a href='https://sq.example/y'>z</a> and ![alt](https://img.example/pic.png) and [t](https://md.example/a)" > "$mm"
lk="$("$TMB" links "$mm" 2>/dev/null)"
printf '%s' "$lk" | grep -qx 'https://sq.example/y' && ok "links: single-quoted href extracted" || bad "links: single-quoted href missed (got: $lk)"
printf '%s' "$lk" | grep -qx 'https://img.example/pic.png' && bad "links: image url should be excluded" || ok "links: image url excluded"
# lint: image whose alt-text is a url is NOT a half-fix (the v3.6 false-positive); single-quoted html half-fix IS
printf '%s\n' "![https://old.example/x](https://img.example/pic.png)" > "$mm"
"$TMB" lint "$mm" >/dev/null 2>&1 && ok "lint: image alt-url is not a half-fix" || bad "lint: image false-positive not fixed"
printf '%s\n' "<a href='https://new.example/y'>https://old.example/x</a>" > "$mm"
"$TMB" lint "$mm" >/dev/null 2>&1 && bad "lint: single-quoted html half-fix missed" || ok "lint: single-quoted html half-fix caught"
rm -f "$mm"
# permalink: reject line 0 and a backwards range (lower-bound + order checks)
out="$("$TMB" permalink "$fix" src.txt 0 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink rejects line 0" || bad "permalink should reject line 0"
out="$("$TMB" permalink "$fix" src.txt 4 2 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "permalink rejects backwards range" || bad "permalink should reject start>end"
# permalink: last line of a file with NO trailing newline is citable (awk NR, not wc -l)
printf 'x\ny\nz' > "$fix/nonl.txt"   # 3 lines, no trailing newline
git -C "$fix" add nonl.txt; git -C "$fix" commit -qm nonl; git -C "$fix" update-ref refs/remotes/origin/main HEAD
"$TMB" permalink "$fix" nonl.txt 3 --ref origin/main >/dev/null 2>&1 && ok "permalink accepts last line w/o trailing newline" || bad "permalink should accept line 3 of a no-trailing-newline file"

# 16. sweep: run prove+lint over a batch of changed .md vs a base ref
printf 'the cat sat on the mat.\n' > "$fix/swa.md"
printf 'see http://old.example/x here.\n' > "$fix/swb.md"
git -C "$fix" add swa.md swb.md; git -C "$fix" commit -qm sweepbase
swbase="$(git -C "$fix" rev-parse HEAD)"
perl -i -pe 's/\bmat\b/[mat](https:\/\/ex.example\/m)/' "$fix/swa.md"                 # clean link-add
printf 'see [http://old.example/x](https://new.example/y) here.\n' > "$fix/swb.md"     # half-fix
"$TMB" sweep "$fix" "$swbase" >/dev/null 2>&1 && bad "sweep should FAIL (swb half-fix)" || ok "sweep fails when a file has a half-fix"
swout="$("$TMB" sweep "$fix" "$swbase" 2>/dev/null)"
printf '%s' "$swout" | grep -q 'HALF-FIX.*swb.md' && ok "sweep names the offending file" || bad "sweep should name swb.md"
git -C "$fix" checkout -q swa.md swb.md 2>/dev/null

# 17. v3.9: --json, lint --fix, --relative, check
j="$fix/j.md"
printf '%s\n' "a [t](https://md.example/a) and ![i](https://img.example/p.png) and [r](./rel.md)" > "$j"
jout="$("$TMB" links "$j" --json 2>/dev/null)"
printf '%s' "$jout" | grep -q '"urls":\["https://md.example/a"\]' && ok "links --json urls (image excluded)" || bad "links --json urls (got: $jout)"
printf '%s' "$jout" | grep -q '"relative":\["./rel.md"\]' && ok "links --json relative" || bad "links --json relative (got: $jout)"
# lint --fix syncs a half-fix to its href, leaving the file clean
printf '%s\n' "see [http://old.example/x](https://new.example/y) ok" > "$j"
"$TMB" lint "$j" --fix >/dev/null 2>&1
"$TMB" lint "$j" >/dev/null 2>&1 && ok "lint --fix repaired the half-fix" || bad "lint --fix should leave it clean"
grep -q '\[https://new.example/y\](https://new.example/y)' "$j" && ok "lint --fix synced text to href" || bad "lint --fix did not sync text to href"
# lint --json reports the offender
printf '%s\n' "see [http://old.example/x](https://new.example/y) ok" > "$j"
ljson="$("$TMB" lint "$j" --json 2>/dev/null)"
printf '%s' "$ljson" | grep -q '"clean":false' && ok "lint --json flags offender" || bad "lint --json should be clean:false"
rm -f "$j"
# check: PASS on a committed link-free post (prove+lint clean, no network), ISSUES on a prose change
printf 'just some prose here.\n' > "$fix/c.md"; git -C "$fix" add c.md; git -C "$fix" commit -qm cbase
"$TMB" check "$fix/c.md" HEAD >/dev/null 2>&1 && ok "check PASS on a clean post" || bad "check should PASS on a clean post"
perl -i -pe 's/prose/PROSE-EDIT/' "$fix/c.md"
"$TMB" check "$fix/c.md" HEAD >/dev/null 2>&1 && bad "check should report ISSUES on a prose change" || ok "check fails on a prose change"
git -C "$fix" checkout -q c.md

# 18. v3.10: reference-style links, version, json error envelope, check prove-skipped, long-url verify
rs="$fix/rs.md"; printf 'see [docs][d].\n\n[d]: https://example.com/ref\n' > "$rs"
"$TMB" links "$rs" | grep -qx 'https://example.com/ref' && ok "links: reference-style def extracted" || bad "links: ref-style def missed"
rm -f "$rs"
"$TMB" version | grep -q '^trustmebro [0-9]' && ok "version prints" || bad "version should print"
"$TMB" version --json | grep -q '"version"' && ok "version --json" || bad "version --json"
djson="$("$TMB" lint /no/such/file --json 2>/dev/null)"
printf '%s' "$djson" | grep -q '"error"' && ok "die emits a json error envelope under --json" || bad "die should emit json error"
# check: a clean new post ABSENT at base -> prove skipped (not a failure), still PASS (link-free, no network)
printf 'brand new prose only.\n' > "$fix/nf.md"
cout="$("$TMB" check "$fix/nf.md" HEAD 2>/dev/null)"
printf '%s' "$cout" | grep -q 'prove: skipped' && ok "check: prove skipped when file absent at base" || bad "check prove-skip (got: $cout)"
printf '%s' "$cout" | grep -q '=> PASS' && ok "check: PASS a clean new post (not false PROSE CHANGED)" || bad "check should PASS a clean new post"
rm -f "$fix/nf.md"
# the long-url batch-verify drop (network-guarded)
if curl -fsS -o /dev/null --max-time 8 https://example.com 2>/dev/null; then
  long="https://example.com/$(printf 'z%.0s' $(seq 1 300))"
  printf '%s\n' "$long" | "$TMB" verify - >/dev/null 2>&1 && bad "batch verify should catch a >255-byte dead url" || ok "batch verify catches a long dead url (no xargs -I drop)"
else ok "long-url verify (skipped, offline)"; fi

# 19. v3.11: code-fence/inline-code blindness, autolinks + bare urls, lint --fix code-protection, check flag-downgrade
cf="$fix/cf.md"
printf 'real [a](https://md.example/a).\n\n```\nex: [b](https://fenced.example/b)\n```\n\ninline `[c](https://inline.example/c)` end.\n' > "$cf"
lk="$("$TMB" links "$cf")"
printf '%s' "$lk" | grep -qx 'https://md.example/a' && ok "links: real link kept" || bad "links: real link dropped"
printf '%s' "$lk" | grep -qE 'fenced.example|inline.example' && bad "links: code-span link should be ignored" || ok "links: ignores fenced + inline code"
printf 'see <https://auto.example/x> and bare https://bare.example/y here.\n' > "$cf"
lk="$("$TMB" links "$cf")"
printf '%s' "$lk" | grep -qx 'https://auto.example/x' && ok "links: angle-bracket autolink extracted" || bad "links: autolink missed"
printf '%s' "$lk" | grep -qx 'https://bare.example/y' && ok "links: bare url extracted" || bad "links: bare url missed"
printf 'doc `[https://old.example/x](https://new.example/y)` ex.\n' > "$cf"; cp "$cf" "$cf.bak"
"$TMB" lint "$cf" --fix >/dev/null 2>&1
diff -q "$cf" "$cf.bak" >/dev/null 2>&1 && ok "lint --fix protects code spans" || bad "lint --fix mutated a code span"
rm -f "$cf" "$cf.bak"
printf 'a [dead][d].\n\n[d]: https://flagged-zzz.invalid\n' > "$fix/flk.md"; git -C "$fix" add flk.md; git -C "$fix" commit -qm flk
"$TMB" flag "$fix/flk.md" "known dead: https://flagged-zzz.invalid" >/dev/null 2>&1
cflag="$("$TMB" check "$fix/flk.md" HEAD 2>/dev/null)"
printf '%s' "$cflag" | grep -q 'flagged, known' && ok "check downgrades a flagged dead link" || bad "check should downgrade a flagged url"
printf '%s' "$cflag" | grep -q '=> PASS' && ok "check PASS when the only failure is flagged" || bad "check should PASS with only-flagged failure"
rm -f "$fix/.tmb-flags.md"

# 20. v3.12: multi-line link text (slurp), linked-image target, html-comment masking
mlx="$fix/ml.md"
printf 'cites [a great\nresource](https://ml.example/x) here.\n' > "$mlx"
"$TMB" links "$mlx" | grep -qx 'https://ml.example/x' && ok "links: multi-line link text (slurp mode)" || bad "links: multi-line link text missed"
printf '[![CI](https://img.example/b.svg)](https://target.example/builds)\n' > "$mlx"
mout="$("$TMB" links "$mlx")"
printf '%s' "$mout" | grep -qx 'https://target.example/builds' && ok "links: linked-image target extracted" || bad "links: linked-image target missed"
printf '%s' "$mout" | grep -q 'img.example' && bad "links: linked-image src should be excluded" || ok "links: linked-image src excluded"
printf 'real [a](https://real.example/a). <!-- [b](https://commented.example/b) -->\n' > "$mlx"
"$TMB" links "$mlx" | grep -q 'commented.example' && bad "links: html-comment link should be masked" || ok "links: html comment masked"
rm -f "$mlx"

# 21. flag-downgrade must be EXACT-url, not substring (a prefix dead url must not ride on a longer flag)
printf 'a [x](https://dead-zzz.invalid/page) and [y](https://dead-zzz.invalid/page-two).\n' > "$fix/pre.md"
git -C "$fix" add pre.md; git -C "$fix" commit -qm pre
"$TMB" flag "$fix/pre.md" "known dead: https://dead-zzz.invalid/page-two" >/dev/null 2>&1
pout="$("$TMB" check "$fix/pre.md" HEAD 2>/dev/null)"
{ printf '%s' "$pout" | grep -q '1 flagged' && printf '%s' "$pout" | grep -q 'ISSUES'; } && ok "flag-downgrade is exact-url (prefix not vouched)" || bad "flag substring false-PASS (got: $pout)"
rm -f "$fix/pre.md" "$fix/.tmb-flags.md"

# 22. tilde-fence --fix protection (the blocking corruption the varied pass found)
tf="$fix/tf.md"
printf 'fix it:\n\n~~~markdown\n[http://old.example/x](https://new.example/y)\n~~~\n' > "$tf"; cp "$tf" "$tf.bak"
"$TMB" lint "$tf" --fix >/dev/null 2>&1
diff -q "$tf" "$tf.bak" >/dev/null 2>&1 && ok "lint --fix protects ~~~ tilde fences" || bad "lint --fix corrupted a tilde-fenced code example"
rm -f "$tf" "$tf.bak"

# 23. trustmebro insert: error only on 0 matches (missed add); wrap the FIRST occurrence; note on multiples
ins="$fix/ins.md"
printf 'a unique raft phrase and a token bucket and another token bucket.\n' > "$ins"
out="$("$TMB" insert "$ins" "no such phrase" https://example.com 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'not found'; } && ok "insert errors on 0 matches (missed add)" || bad "insert should error on a missing phrase"
if curl -fsS -o /dev/null --max-time 8 https://example.com 2>/dev/null; then
  "$TMB" insert "$ins" "raft phrase" https://example.com >/dev/null 2>&1
  grep -qF '[raft phrase](https://example.com)' "$ins" && ok "insert wraps a unique match" || bad "insert should wrap a unique phrase"
  out2="$("$TMB" insert "$ins" "token bucket" https://example.com 2>&1)"; rc2=$?
  { [ "$rc2" -eq 0 ] && printf '%s' "$out2" | grep -q 'citable occurrences'; } && ok "insert >1 links first + notes (no error)" || bad "insert >1 should link first + note"
  [ "$(grep -coF '[token bucket](https://example.com)' "$ins")" = "1" ] && ok "insert wraps only the FIRST of several" || bad "insert should wrap only the first occurrence"
else ok "insert wrap/multi (skipped, offline)"; fi
rm -f "$ins"

# 23b. v5.1.1: insert never matches a term inside the leading yaml frontmatter (would corrupt the title)
if curl -fsS -o /dev/null --max-time 8 https://example.com 2>/dev/null; then
  fm="$fix/fm.md"
  printf -- '---\ntitle: "my agent post"\n---\n\nthe agent runs here.\n' > "$fm"
  "$TMB" insert "$fm" "agent" https://example.com >/dev/null 2>&1
  { grep -qF 'title: "my agent post"' "$fm" && grep -qF 'the [agent](https://example.com) runs here.' "$fm"; } \
    && ok "insert skips frontmatter, wraps the body occurrence" || bad "insert must skip frontmatter + wrap the body"
  rm -f "$fm"
else ok "insert frontmatter-skip (skipped, offline)"; fi

# 24. v3.18: insert + prove are code-aware (the blocking corrupted-but-vouched bug)
cz="$fix/cz.md"
printf 'install with `pip install reqlib` to begin.\n' > "$cz"; git -C "$fix" add cz.md; git -C "$fix" commit -qm cz
out="$("$TMB" insert "$cz" "reqlib" https://example.com 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'citable prose'; } && ok "insert refuses a phrase that only appears in code" || bad "insert should refuse a code-only phrase"
# prove FAILS on a link injected into a fenced code block (was a false PASS)
printf 'see:\n\n```\nwidgetlib here\n```\n' > "$cz"; git -C "$fix" add cz.md; git -C "$fix" commit -qm cz2
perl -i -pe 's/widgetlib here/[widgetlib](https:\/\/example.com) here/' "$cz"
"$TMB" prove "$cz" HEAD >/dev/null 2>&1 && bad "prove should FAIL on an in-code link injection" || ok "prove catches a link injected into code"
# double-insert leaves no nested [[..](..)](..)
printf 'we use widgetlib in prod.\n' > "$cz"; git -C "$fix" add cz.md; git -C "$fix" commit -qm cz3
if curl -fsS -o /dev/null --max-time 8 https://example.com 2>/dev/null; then
  "$TMB" insert "$cz" "widgetlib" https://example.com >/dev/null 2>&1
  "$TMB" insert "$cz" "widgetlib" https://example.com >/dev/null 2>&1
  grep -q '\[\[' "$cz" && bad "double-insert nested the link" || ok "double-insert does not nest (skips existing link)"
else ok "double-insert (skipped, offline)"; fi
rm -f "$cz"

# TMB_JOBS validation: a bad value must die LOUD at dispatch, not silently disable verification (offline,
# the dispatch guard fires before any network). guards the fail-open where a typo flips check ISSUES->PASS.
out="$(printf 'https://x\n' | TMB_JOBS=garbage "$TMB" verify - 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "TMB_JOBS=garbage dies (no silent fail-open)" || bad "TMB_JOBS=garbage should die (out='$out' rc=$rc)"
out="$(printf 'https://x\n' | TMB_JOBS=-5 "$TMB" verify - 2>/dev/null)"; rc=$?
{ [ -z "$out" ] && [ "$rc" -ne 0 ]; } && ok "TMB_JOBS=-5 dies" || bad "TMB_JOBS=-5 should die (rc=$rc)"

# json builders escape byte-identically to _jesc: a TAB in a relative target -> \t (short form), not a raw tab.
jt="$fix/jt.md"; printf 'x [a](p\tq.md) y\n' > "$jt"
out="$(TMB_JSON=1 "$TMB" links "$jt" 2>/dev/null)"
case "$out" in *'p\tq.md'*) ok "json escapes tab as backslash-t (byte-identical to _jesc)";; *) bad "json tab-escape got: $out";; esac
rm -f "$jt"

# (the bash+perl broken-perl fail-open test was removed in the node port , node is the runtime, there is no
# perl gate; if node runs the script, the engine works. the dep surface is now node + git only.)

# bare-url scanner must NOT manufacture a truncated phantom of a paren-url (cite's own insert produces these:
# wikipedia _(computer_science) disambig pages). links should yield the full url once, no truncated dup.
pp="$fix/paren.md"; printf 'we use [paxos](https://en.wikipedia.org/wiki/Paxos_(computer_science)) here.\n' > "$pp"
plout="$("$TMB" links "$pp")"
{ printf '%s\n' "$plout" | grep -qxF 'https://en.wikipedia.org/wiki/Paxos_(computer_science)' && ! printf '%s\n' "$plout" | grep -qxF 'https://en.wikipedia.org/wiki/Paxos_'; } && ok "no phantom truncated dup of a paren-url" || bad "paren-url phantom: $plout"
rm -f "$pp"

# lint must catch a url-as-text half-fix even when the link text has LEADING whitespace (markdown renders
# link text trimmed, so " https://x" is the same visible-url half-fix as "https://x").
lw="$fix/leadws.md"; printf 'see [ https://shown.example](https://real.example) ok.\n' > "$lw"
"$TMB" lint "$lw" >/dev/null 2>&1 && bad "lint missed a leading-whitespace half-fix (fail-open)" || ok "lint catches a leading-whitespace url-as-text half-fix"
rm -f "$lw"

# a directory path gives a clean 'no file' error, not a raw node EISDIR leak (the lost [ -f ] check)
out="$("$TMB" links "$fix" 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'no file' && ! printf '%s' "$out" | grep -qi 'EISDIR'; } && ok "directory path -> clean 'no file' error" || bad "directory should give clean error (got: $out)"

# prove must NOT false-fail on a pure trailing-newline delta (editors add a final newline on save)
nlf="$fix/eofnl.md"; printf 'a claim worth citing here.\nmore prose.' > "$nlf"   # committed WITHOUT trailing newline
git -C "$fix" add eofnl.md; git -C "$fix" commit -qm eofnl >/dev/null
printf 'a claim worth [citing](https://example.com) here.\nmore prose.\n' > "$nlf"   # link added + trailing newline
"$TMB" prove "$nlf" HEAD >/dev/null 2>&1 && ok "prove ignores a trailing-newline-only delta" || bad "prove false-failed on an EOF newline"
git -C "$fix" rm -q eofnl.md >/dev/null 2>&1; git -C "$fix" commit -qm rmeof >/dev/null 2>&1; rm -f "$nlf"

# insert must REFUSE a phrase that only appears inside an autolink (<https://...>), not corrupt it
al="$fix/auto.md"; printf 'see <https://en.wikipedia.org/wiki/Paxos> for details.\n' > "$al"
"$TMB" insert "$al" Paxos https://example.com >/dev/null 2>&1 && bad "insert wrapped inside an autolink" || ok "insert refuses a phrase only inside an autolink"
grep -q '\[Paxos\]' "$al" && bad "insert corrupted the autolink" || ok "autolink left intact"
rm -f "$al"

# insert must REFUSE a phrase that only appears inside an IMAGE's alt text, not corrupt the image markup
im="$fix/img.md"; printf 'the chart ![global temperature rise since 1880](https://example.com/c.png) is clear.\n' > "$im"
"$TMB" insert "$im" "temperature rise" https://example.com >/dev/null 2>&1 && bad "insert wrapped inside image alt text" || ok "insert refuses a phrase only inside image alt text"
grep -q '!\[global temperature rise since 1880\]' "$im" && ok "image markup left intact" || bad "insert corrupted the image"
rm -f "$im"

# insert must not corrupt a linked-image's OUTER href, nor an html <img> tag
li="$fix/linkimg.md"; printf 'banner [![logo](https://i.co/l.png)](https://example.com/landingpage) here.\n' > "$li"
"$TMB" insert "$li" landingpage https://example.org >/dev/null 2>&1 && bad "insert wrapped a linked-image outer href" || ok "insert refuses inside a linked-image outer href"
grep -qF '](https://example.com/landingpage)' "$li" && ok "linked-image outer href intact" || bad "insert corrupted the linked-image href"
rm -f "$li"
ht="$fix/imgtag.md"; printf 'logo <img src="https://example.com/brandlogo.png"> shown.\n' > "$ht"
"$TMB" insert "$ht" brandlogo https://example.org >/dev/null 2>&1 && bad "insert wrapped inside an <img> tag" || ok "insert refuses inside an html <img> tag"
grep -qF 'src="https://example.com/brandlogo.png"' "$ht" && ok "<img> tag intact" || bad "insert corrupted the <img> tag"
rm -f "$ht"

# HTML articles are first-class: <pre>/<code> are code regions (like markdown fences), and insert into a
# .html file writes an <a href> anchor, not markdown.
hp="$fix/article.html"; printf '<p>real prose names raft here.</p>\n<pre><code>example [x](https://example.com/in-code) inside code</code></pre>\n<p>inline <code>https://example.com/inline-code</code> too.</p>\n' > "$hp"
hl="$("$TMB" links "$hp")"
{ ! printf '%s' "$hl" | grep -q 'in-code'; } && ok "html <pre>/<code> masked from links" || bad "html code-region not masked: $hl"
"$TMB" insert "$hp" "example" https://example.org >/dev/null 2>&1 && bad "insert wrapped a phrase only inside html <pre><code>" || ok "insert refuses a phrase only inside html <pre>/<code>"
tmbs insert "$hp" "raft" https://ok.test/raft >/dev/null 2>&1
grep -qF '<a href="https://ok.test/raft">raft</a>' "$hp" && ok "insert writes an <a href> anchor in a .html file" || bad "insert did not write html anchor"
rm -f "$hp"

# TMB_JOBS is scoped to verify/check/sweep: a stray value must NOT kill non-parallel commands...
out="$(TMB_JOBS=auto "$TMB" prove "$fix/src.txt" HEAD 2>&1)"
printf '%s' "$out" | grep -q 'TMB_JOBS' && bad "TMB_JOBS falsely gates prove" || ok "TMB_JOBS does not gate non-parallel commands"
# ...but it DOES still gate verify.
out="$(printf 'https://x\n' | TMB_JOBS=auto "$TMB" verify - 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'TMB_JOBS'; } && ok "TMB_JOBS still gates verify" || bad "TMB_JOBS should gate verify (out='$out' rc=$rc)"

# `--` ends option parsing: a reason/phrase that IS a flag token must be taken literally, not swallowed.
rm -f "$fix/.tmb-flags.md"
"$TMB" flag "$fix/src.txt" -- --json --fix >/dev/null 2>&1
grep -q -- '--json --fix' "$fix/.tmb-flags.md" 2>/dev/null && ok "-- escapes flag tokens (literal reason recorded)" || bad "-- should record '--json --fix' as a literal reason"
# without --, the greedy scan strips them (documented behavior, the reason this escape exists)
rm -f "$fix/.tmb-flags.md"

# ---- insert: where a link may and may not go (all against the stubbed fetch) ----
# same <file> <expected content> check for every case below
same() { [ "$(cat "$1")" = "$2" ]; }
iw="$fix/iw.md"

# a term that is a substring of a longer word is not a match: skip "last", wrap the real word
printf 'The last raft post. an ast is a tree.\n' > "$iw"
tmbs insert "$iw" ast https://ok.test/ast >/dev/null 2>&1
same "$iw" 'The last raft post. an [ast](https://ok.test/ast) is a tree.' && ok "insert skips a substring of a longer word" || bad "insert linked inside a word (got: $(cat "$iw"))"
# only inside longer words -> refuse, file untouched
printf 'the last broadcast was fastest.\n' > "$iw"
out="$(tmbs insert "$iw" ast https://ok.test/ast 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'longer word' && same "$iw" 'the last broadcast was fastest.'; } && ok "insert refuses a term found only inside longer words" || bad "insert should refuse a substring-only term (rc=$rc got: $(cat "$iw"))"
# letters with accents and digits count as word characters too
printf 'a café1 and a naïve cafés, then café.\n' > "$iw"
tmbs insert "$iw" café https://ok.test/c >/dev/null 2>&1
same "$iw" 'a café1 and a naïve cafés, then [café](https://ok.test/c).' && ok "insert word edges cover accents and digits" || bad "insert word edge (got: $(cat "$iw"))"
# a phrase that starts or ends with punctuation still matches
printf 'we write C++ and .NET daily.\n' > "$iw"
tmbs insert "$iw" 'C++' https://ok.test/cpp >/dev/null 2>&1
tmbs insert "$iw" '.NET' https://ok.test/net >/dev/null 2>&1
same "$iw" 'we write [C++](https://ok.test/cpp) and [.NET](https://ok.test/net) daily.' && ok "insert matches a phrase with punctuation at its edge" || bad "insert punctuation-edge phrase (got: $(cat "$iw"))"
# a term at the very start and at the very end of the document (no trailing newline)
printf 'raft keeps the log in order' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" '[raft](https://ok.test/raft) keeps the log in order' && ok "insert wraps a term at the start of the document" || bad "insert at start (got: $(cat "$iw"))"
printf 'the log is kept in order by raft' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" 'the log is kept in order by [raft](https://ok.test/raft)' && ok "insert wraps a term at the end of the document" || bad "insert at end (got: $(cat "$iw"))"
# the same term twice: the first is wrapped, the second is left, and a note says so
printf 'raft is simple. raft is also strict.\n' > "$iw"
out="$(tmbs insert "$iw" raft https://ok.test/raft 2>&1)"
{ same "$iw" '[raft](https://ok.test/raft) is simple. raft is also strict.' && printf '%s' "$out" | grep -q '2 citable occurrences'; } && ok "insert wraps only the first of two and notes the second" || bad "insert twice (got: $(cat "$iw") / $out)"
# a dead url is refused and the file is left alone
printf 'raft is simple.\n' > "$iw"
tmbs insert "$iw" raft https://dead.test/raft >/dev/null 2>&1 && bad "insert accepted a dead url" || ok "insert refuses a dead url"
same "$iw" 'raft is simple.' && ok "a refused insert leaves the file alone" || bad "refused insert changed the file"

# inline code and a fenced block are skipped; the prose occurrence after them is wrapped
printf 'run `raft init` first.\n\n```\nraft start\n```\n\nthen raft works.\n' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" "$(printf 'run `raft init` first.\n\n```\nraft start\n```\n\nthen [raft](https://ok.test/raft) works.')" && ok "insert skips inline code and a fenced block" || bad "insert touched code (got: $(cat "$iw"))"
# an existing link: neither its text nor its url is touched
printf 'read [the raft paper](https://x.example/raft.pdf) on raft.\n' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" 'read [the raft paper](https://x.example/raft.pdf) on [raft](https://ok.test/raft).' && ok "insert skips an existing link's text and url" || bad "insert touched an existing link (got: $(cat "$iw"))"
# the same, for a link that carries a title
printf 'read [the raft paper](https://x.example/raft.pdf "the raft paper") on raft.\n' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" 'read [the raft paper](https://x.example/raft.pdf "the raft paper") on [raft](https://ok.test/raft).' && ok "insert skips a link that has a title" || bad "insert broke a titled link (got: $(cat "$iw"))"
# the same, for a reference-style link and its definition line
printf 'read [the raft paper][raft] on raft.\n\n[raft]: https://x.example/raft.pdf\n' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" "$(printf 'read [the raft paper][raft] on [raft](https://ok.test/raft).\n\n[raft]: https://x.example/raft.pdf')" && ok "insert skips a reference-style link and its definition" || bad "insert broke a reference-style link (got: $(cat "$iw"))"
# a bare url is left whole
printf 'see https://en.example/wiki/Paxos for Paxos.\n' > "$iw"
tmbs insert "$iw" Paxos https://ok.test/p >/dev/null 2>&1
same "$iw" 'see https://en.example/wiki/Paxos for [Paxos](https://ok.test/p).' && ok "insert skips a bare url" || bad "insert linked inside a bare url (got: $(cat "$iw"))"
printf 'see https://en.example/wiki/Paxos for more.\n' > "$iw"
tmbs insert "$iw" Paxos https://ok.test/p >/dev/null 2>&1 && bad "insert wrapped a term found only in a bare url" || ok "insert refuses a term found only in a bare url"
same "$iw" 'see https://en.example/wiki/Paxos for more.' && ok "bare url left intact" || bad "insert corrupted a bare url (got: $(cat "$iw"))"
# toml frontmatter (+++) is skipped like yaml frontmatter
printf -- '+++\ntitle = "raft post"\n+++\n\nraft is nice.\n' > "$iw"
tmbs insert "$iw" raft https://ok.test/raft >/dev/null 2>&1
same "$iw" "$(printf -- '+++\ntitle = "raft post"\n+++\n\n[raft](https://ok.test/raft) is nice.')" && ok "insert skips toml frontmatter" || bad "insert linked inside toml frontmatter (got: $(cat "$iw"))"
rm -f "$iw"

# html: a tag's name and its attributes are never touched
ih="$fix/ih.html"
printf '<section class="section">a section here</section>\n' > "$ih"
tmbs insert "$ih" section https://ok.test/s >/dev/null 2>&1
same "$ih" '<section class="section">a <a href="https://ok.test/s">section</a> here</section>' && ok "insert skips an html tag name and attribute" || bad "insert touched an html tag (got: $(cat "$ih"))"
# html: an existing anchor's text and href are never touched
printf '<p><a href="https://x.example/raft">the raft paper</a> on raft.</p>\n' > "$ih"
tmbs insert "$ih" raft https://ok.test/raft >/dev/null 2>&1
same "$ih" '<p><a href="https://x.example/raft">the raft paper</a> on <a href="https://ok.test/raft">raft</a>.</p>' && ok "insert skips an existing html anchor" || bad "insert touched an html anchor (got: $(cat "$ih"))"
# html: text inside <title>, <style> and <script> is not prose
printf '<html><head><title>raft explained</title></head>\n<body><style>.raft{color:red}</style><script>var raft = 1;</script>\n<p>raft is nice.</p></body></html>\n' > "$ih"
tmbs insert "$ih" raft https://ok.test/raft >/dev/null 2>&1
same "$ih" "$(printf '<html><head><title>raft explained</title></head>\n<body><style>.raft{color:red}</style><script>var raft = 1;</script>\n<p><a href="https://ok.test/raft">raft</a> is nice.</p></body></html>')" && ok "insert skips <title>, <style> and <script>" || bad "insert linked inside title/style/script (got: $(cat "$ih"))"
rm -f "$ih"

# insert says so when the url it verified landed somewhere else (verify already did)
rd="$fix/rd.md"; printf 'the widget works.\n' > "$rd"
out="$(tmbs insert "$rd" widget https://moved.test/old 2>&1)"
printf '%s' "$out" | grep -q 'redirected to https://landing.test/home' && ok "insert notes a redirected url" || bad "insert hid a redirect (got: $out)"
printf 'the widget works.\n' > "$rd"
out="$(tmbs insert "$rd" widget https://ok.test/w 2>&1)"
printf '%s' "$out" | grep -q 'redirected' && bad "insert reported a redirect that did not happen" || ok "insert is quiet when the url did not redirect"
rm -f "$rd"

# prove: an image is content, not link markup. dropping one, adding one or swapping its file must FAIL
pi="$fix/pimg.md"
printf 'a ![cat](x.png) here and a dog.\n' > "$pi"; git -C "$fix" add pimg.md; git -C "$fix" commit -qm pimg
printf 'a cat here and a dog.\n' > "$pi"
"$TMB" prove "$pi" >/dev/null 2>&1 && bad "prove passed an image turned into plain text" || ok "prove fails when an image becomes plain text"
printf 'a ![cat](x.png) here and a ![dog](y.png).\n' > "$pi"
"$TMB" prove "$pi" >/dev/null 2>&1 && bad "prove passed a word turned into an image" || ok "prove fails when a word becomes an image"
printf 'a ![cat](other.png) here and a dog.\n' > "$pi"
"$TMB" prove "$pi" >/dev/null 2>&1 && bad "prove passed a swapped image file" || ok "prove fails when an image's file changes"
# ...but putting a link around an image, or around a word next to it, is still only link markup
printf 'a [![cat](x.png)](https://example.com/cat) here and a [dog](https://example.com/dog).\n' > "$pi"
"$TMB" prove "$pi" >/dev/null 2>&1 && ok "prove passes when a link is put around an image" || bad "prove should pass a link added around an image"
# the failure shows the changed line without needing a `diff` command on the PATH
printf 'a ![cat](x.png) here and a bird.\n' > "$pi"
nb="$(mktemp -d)"; ln -s "$(command -v node)" "$nb/node"; ln -s "$(command -v git)" "$nb/git"
if PATH="$nb" git --version >/dev/null 2>&1; then
  out="$(PATH="$nb" "$TMB" prove "$pi" 2>&1)"
  { printf '%s' "$out" | grep -qF '< a ![cat](x.png) here and a dog.' && printf '%s' "$out" | grep -qF '> a ![cat](x.png) here and a bird.'; } && ok "prove shows the changed line with no diff command" || bad "prove showed no diff without a diff command (got: $out)"
else ok "prove diff without a diff command (skipped, git does not run from a bare PATH here)"; fi
rm -rf "$nb"
git -C "$fix" checkout -q pimg.md

# lint: a label that only STARTS with a url has real words in it. not a half-fix, and --fix must not eat it
lb="$fix/label.md"
printf '[https://x.example (the spec, section 4)](https://y.example/abc)\n' > "$lb"
"$TMB" lint "$lb" >/dev/null 2>&1 && ok "lint: a label that starts with a url is not a half-fix" || bad "lint flagged a label with words in it"
"$TMB" lint "$lb" --fix >/dev/null 2>&1
same "$lb" '[https://x.example (the spec, section 4)](https://y.example/abc)' && ok "lint --fix keeps the words of a label that starts with a url" || bad "lint --fix deleted words (got: $(cat "$lb"))"
printf '<a href="https://y.example/abc">https://x.example (the spec)</a>\n' > "$lb"
"$TMB" lint "$lb" --fix >/dev/null 2>&1
same "$lb" '<a href="https://y.example/abc">https://x.example (the spec)</a>' && ok "lint --fix keeps the words of an html label too" || bad "lint --fix deleted html words (got: $(cat "$lb"))"
# a lone trailing slash is not a mismatch
printf '[https://x.example](https://x.example/) and <a href="https://z.example">https://z.example/</a>\n' > "$lb"
"$TMB" lint "$lb" >/dev/null 2>&1 && ok "lint: a trailing-slash-only difference is not a half-fix" || bad "lint flagged a trailing-slash-only difference"
# --fix repairs the leading-whitespace half-fix that lint reports
printf 'see [ https://shown.example](https://real.example) ok.\n' > "$lb"
"$TMB" lint "$lb" --fix >/dev/null 2>&1
same "$lb" 'see [ https://real.example](https://real.example) ok.' && ok "lint --fix repairs a leading-whitespace half-fix" || bad "lint --fix left a half-fix it reports (got: $(cat "$lb"))"
rm -f "$lb"

# permalink: a file name with a space is url-encoded, and --ref on an unpushed commit warns
printf 'a\nb\n' > "$fix/my file.txt"; git -C "$fix" add "my file.txt"; git -C "$fix" commit -qm spacefile
psha="$(git -C "$fix" rev-parse HEAD)"
got="$("$TMB" permalink "$fix" "my file.txt" 1 --ref HEAD 2>"$fix/perr")"
[ "$got" = "https://github.com/acme/widget/blob/$psha/my%20file.txt#L1" ] && ok "permalink url-encodes a space in the path" || bad "permalink path encoding got: $got"
grep -q 'not on any remote branch' "$fix/perr" && ok "permalink --ref warns on an unpushed commit" || bad "permalink --ref was silent on an unpushed commit"
git -C "$fix" update-ref refs/remotes/origin/main HEAD
"$TMB" permalink "$fix" "my file.txt" 1 --ref origin/main >/dev/null 2>"$fix/perr"
grep -q 'not on any remote branch' "$fix/perr" && bad "permalink --ref warned on a pushed commit" || ok "permalink --ref is quiet on a pushed commit"
rm -f "$fix/perr"

# sweep covers changed .html files too, not only .md
printf '<p>the cat sat on the mat.</p>\n' > "$fix/swh.html"
git -C "$fix" add swh.html; git -C "$fix" commit -qm sweephtml
shbase="$(git -C "$fix" rev-parse HEAD)"
printf '<p>the dog sat on the mat.</p>\n' > "$fix/swh.html"
shout="$("$TMB" sweep "$fix" "$shbase" 2>/dev/null)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$shout" | grep -q 'PROSE-CHANGED.*swh.html'; } && ok "sweep catches a prose change in a .html file" || bad "sweep ignored a changed .html file (got: $shout)"
git -C "$fix" checkout -q swh.html

# html: a ">" inside a quoted attribute value does not end the tag, so the attribute is never a match
qa="$fix/qa.html"
printf '<p data-note="a > raft">raft</p>\n' > "$qa"
tmbs insert "$qa" raft https://ok.test/raft >/dev/null 2>&1
same "$qa" '<p data-note="a > raft"><a href="https://ok.test/raft">raft</a></p>' && ok "insert skips a double-quoted attribute that holds a >" || bad "insert wrote into a quoted attribute (got: $(cat "$qa"))"
printf "<p data-note='a > raft' class=\"x\">only words here</p>\n" > "$qa"
tmbs insert "$qa" raft https://ok.test/raft >/dev/null 2>&1 && bad "insert wrapped a term found only in a single-quoted attribute" || ok "insert refuses a term found only in a single-quoted attribute that holds a >"
same "$qa" "<p data-note='a > raft' class=\"x\">only words here</p>" && ok "quoted attribute left intact" || bad "insert corrupted a quoted attribute (got: $(cat "$qa"))"
# an apostrophe in an unquoted attribute value does not swallow the text after the tag
printf "<p title=it's>raft isn't hard</p>\n" > "$qa"
tmbs insert "$qa" raft https://ok.test/raft >/dev/null 2>&1
same "$qa" "<p title=it's><a href=\"https://ok.test/raft\">raft</a> isn't hard</p>" && ok "insert still finds prose after a tag with a stray apostrophe" || bad "insert lost the prose after a stray apostrophe (got: $(cat "$qa"))"
# a doctype is a tag too
printf '<!DOCTYPE html>\n<p>html is a format.</p>\n' > "$qa"
tmbs insert "$qa" html https://ok.test/html >/dev/null 2>&1
same "$qa" "$(printf '<!DOCTYPE html>\n<p><a href="https://ok.test/html">html</a> is a format.</p>')" && ok "insert skips the doctype" || bad "insert wrote into the doctype (got: $(cat "$qa"))"
rm -f "$qa"

# a bare url runs to the end of what a url can hold: an apostrophe does not cut it short
bu="$fix/bu.md"
printf "see https://example.org/O'Reilly then Reilly.\n" > "$bu"
tmbs insert "$bu" Reilly https://ok.test/r >/dev/null 2>&1
same "$bu" "see https://example.org/O'Reilly then [Reilly](https://ok.test/r)." && ok "insert skips a bare url that holds an apostrophe" || bad "insert cut a bare url at an apostrophe (got: $(cat "$bu"))"
printf "see https://example.org/O'Reilly now.\n" > "$bu"
tmbs insert "$bu" Reilly https://ok.test/r >/dev/null 2>&1 && bad "insert wrapped a term found only after an apostrophe in a bare url" || ok "insert refuses a term found only after an apostrophe in a bare url"
same "$bu" "see https://example.org/O'Reilly now." && ok "bare url with an apostrophe left intact" || bad "insert corrupted a bare url with an apostrophe (got: $(cat "$bu"))"
# brackets, commas and letters outside ascii are part of a bare url as well
printf 'see https://en.example/wiki/Raft_(algorithm),v2 and https://ja.example/wiki/日本 then algorithm v2 日本.\n' > "$bu"
tmbs insert "$bu" algorithm https://ok.test/a >/dev/null 2>&1
tmbs insert "$bu" v2 https://ok.test/v >/dev/null 2>&1
tmbs insert "$bu" 日本 https://ok.test/j >/dev/null 2>&1
same "$bu" 'see https://en.example/wiki/Raft_(algorithm),v2 and https://ja.example/wiki/日本 then [algorithm](https://ok.test/a) [v2](https://ok.test/v) [日本](https://ok.test/j).' && ok "insert skips brackets, commas and non-ascii letters in a bare url" || bad "insert cut a bare url (got: $(cat "$bu"))"
rm -f "$bu"

# lint --fix only rewrites a label that is plain text. a label that holds markup is left alone, and it says so
lm="$fix/lm.html"
printf '<a href="https://ok.test"><img src="logo.png">https://old.test</a>\n' > "$lm"
out="$("$TMB" lint "$lm" --fix 2>&1)"; rc=$?
same "$lm" '<a href="https://ok.test"><img src="logo.png">https://old.test</a>' && ok "lint --fix keeps an image inside a link label" || bad "lint --fix deleted markup from a label (got: $(cat "$lm"))"
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'holds markup'; } && ok "lint --fix says it left a label with markup alone" || bad "lint --fix was silent about a skipped label (rc=$rc out: $out)"
printf '<a href="https://ok.test"><b>https://old.test</b></a>\n' > "$lm"
"$TMB" lint "$lm" --fix >/dev/null 2>&1
same "$lm" '<a href="https://ok.test"><b>https://old.test</b></a>' && ok "lint --fix keeps a tag wrapped around the shown url" || bad "lint --fix dropped a tag from a label (got: $(cat "$lm"))"
jout="$("$TMB" lint "$lm" --fix --json 2>/dev/null)"
printf '%s' "$jout" | grep -q '"skipped":1' && ok "lint --fix --json counts the skipped label" || bad "lint --fix --json skipped count (got: $jout)"
# a plain-text html label is still repaired
printf '<a href="https://new.example/y">https://old.example/x</a>\n' > "$lm"
"$TMB" lint "$lm" --fix >/dev/null 2>&1
same "$lm" '<a href="https://new.example/y">https://new.example/y</a>' && ok "lint --fix repairs a plain-text html label" || bad "lint --fix left a plain html half-fix (got: $(cat "$lm"))"
rm -f "$lm"

# prove + sweep: an image's target is content wherever the image sits
printf '<a href="https://ok.test/page"><img src="https://img.test/old.png"></a>\n' > "$fix/pa.html"
printf '![cat][catpic] and ![dog][] and ![bird] and [docs][d]\n\n[catpic]: https://img.test/old-cat.png\n[dog]: https://img.test/old-dog.png\n[bird]: https://img.test/old-bird.png\n[d]: https://docs.test/old\n' > "$fix/pr.md"
printf 'see [<img src="https://img.test/old.png">](https://ok.test/page) here.\n' > "$fix/pm.md"
git -C "$fix" add pa.html pr.md pm.md; git -C "$fix" commit -qm imgtargets
pabase="$(git -C "$fix" rev-parse HEAD)"
# controls: repointing the links themselves is still only link markup
perl -i -pe 's#ok.test/page#ok.test/other#' "$fix/pa.html" "$fix/pm.md"
perl -i -pe 's#docs.test/old#docs.test/new#' "$fix/pr.md"
{ "$TMB" prove "$fix/pa.html" >/dev/null 2>&1 && "$TMB" prove "$fix/pr.md" >/dev/null 2>&1 && "$TMB" prove "$fix/pm.md" >/dev/null 2>&1; } && ok "prove passes when only the link around an image is repointed" || bad "prove should pass a repointed link around an image"
git -C "$fix" checkout -q pa.html pr.md pm.md
perl -i -pe 's#old.png#new.png#' "$fix/pa.html"
"$TMB" prove "$fix/pa.html" >/dev/null 2>&1 && bad "prove passed a swapped image src inside an html anchor" || ok "prove fails when an image src inside an html anchor changes"
perl -i -pe 's#old.png#new.png#' "$fix/pm.md"
"$TMB" prove "$fix/pm.md" >/dev/null 2>&1 && bad "prove passed a swapped html image inside a markdown link" || ok "prove fails when an html image inside a markdown link changes"
for kind in cat dog bird; do
  git -C "$fix" checkout -q pr.md
  perl -i -pe "s#old-$kind#new-$kind#" "$fix/pr.md"
  "$TMB" prove "$fix/pr.md" >/dev/null 2>&1 && bad "prove passed a swapped reference definition behind an image ($kind)" || ok "prove fails when the reference definition behind an image changes ($kind)"
done
swout="$("$TMB" sweep "$fix" "$pabase" 2>/dev/null)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$swout" | grep -q 'PROSE-CHANGED  pa.html' && printf '%s' "$swout" | grep -q 'PROSE-CHANGED  pr.md' && printf '%s' "$swout" | grep -q 'PROSE-CHANGED  pm.md'; } && ok "sweep catches the swapped image targets" || bad "sweep passed swapped image targets (got: $swout)"
git -C "$fix" checkout -q pa.html pr.md pm.md

# sweep reads changed paths exactly as git stores them: a non-ascii name and a name with a space
printf '<p>old text</p>\n' > "$fix/café.html"
printf 'old text here.\n' > "$fix/my post.md"
git -C "$fix" add 'café.html' 'my post.md'; git -C "$fix" commit -qm oddnames
onbase="$(git -C "$fix" rev-parse HEAD)"
printf '<p>new text</p>\n' > "$fix/café.html"
printf 'new text here.\n' > "$fix/my post.md"
swout="$("$TMB" sweep "$fix" "$onbase" 2>/dev/null)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$swout" | grep -q 'PROSE-CHANGED  café.html'; } && ok "sweep checks a file with a non-ascii name" || bad "sweep mishandled a non-ascii file name (got: $swout)"
printf '%s' "$swout" | grep -q 'DELETED.*caf' && bad "sweep called an edited non-ascii file deleted" || ok "sweep does not call an edited non-ascii file deleted"
printf '%s' "$swout" | grep -q 'PROSE-CHANGED  my post.md' && ok "sweep checks a file with a space in its name" || bad "sweep mishandled a file name with a space (got: $swout)"
git -C "$fix" checkout -q 'café.html' 'my post.md'

# ---- html links: the opening tag is read with the one tag rule, and only an attribute named href counts ----
la="$fix/la.html"
# <file> <opening tag>: the output is as well-formed as the input: quotes still pair up, the opening tag is
# there byte for byte, and the anchor is still closed
anchor_ok() {
  local dq sq
  dq="$(tr -cd '"' < "$1" | wc -c)"; sq="$(tr -cd "'" < "$1" | wc -c)"
  [ $((dq % 2)) -eq 0 ] && [ $((sq % 2)) -eq 0 ] && grep -qF -- "$2" "$1" && grep -q '</a>$' "$1"
}
n=0
for open in \
  '<a href="https://ok.test">' \
  '<a href="https://ok.test" title="a > b">' \
  '<a href="https://ok.test" title="a >https://hint.test">' \
  '<a data-href="https://hint.test" href="https://ok.test">' \
  '<a data-href="https://hint.test" href="https://ok.test" title="a > b">' \
  '<a data-href="https://hint.test" href="https://ok.test" title="a >https://hint.test">' \
  "<a title='a > b' HREF='https://ok.test'>" \
  '<a xlink:href="https://hint.test" title="href=https://hint.test" href=https://ok.test>'
do
  n=$((n+1))
  printf '%s\n' "${open}https://old.test</a>" > "$la"
  "$TMB" lint "$la" >/dev/null 2>&1 && bad "lint missed html half-fix shape $n: $open" || ok "lint flags html half-fix shape $n"
  "$TMB" lint "$la" --fix >/dev/null 2>&1
  same "$la" "${open}https://ok.test</a>" && ok "lint --fix syncs shape $n to its real href" || bad "lint --fix shape $n (got: $(cat "$la"))"
  anchor_ok "$la" "$open" && ok "lint --fix output for shape $n is still well-formed" || bad "lint --fix wrote broken html for shape $n (got: $(cat "$la"))"
done
# an attribute that only looks like href is not one: no href, so not a link to check or rewrite
for open in '<a data-href="https://hint.test">' '<a name="x" title="href=https://hint.test">'; do
  n=$((n+1))
  printf '%s\n' "${open}https://old.test</a>" > "$la"
  "$TMB" lint "$la" >/dev/null 2>&1 && ok "lint ignores an anchor with no real href ($n)" || bad "lint read a look-alike as href ($n): $open"
  "$TMB" lint "$la" --fix >/dev/null 2>&1
  same "$la" "${open}https://old.test</a>" && ok "lint --fix leaves an anchor with no real href alone ($n)" || bad "lint --fix rewrote from a look-alike href ($n) (got: $(cat "$la"))"
done
# an opening tag that cannot be read (a quote that never closes) is left byte for byte and reported
printf '%s\n' '<p><a href="https://ok.test title=x>https://old.test</a> and <a href="https://ok.test">https://old.test</a></p>' > "$la"
out="$("$TMB" lint "$la" --fix 2>&1)"
same "$la" '<p><a href="https://ok.test title=x>https://old.test</a> and <a href="https://ok.test">https://ok.test</a></p>' && ok "lint --fix leaves an unreadable tag untouched and fixes the one after it" || bad "lint --fix guessed at an unreadable tag (got: $(cat "$la"))"
printf '%s' "$out" | grep -q 'could not be read' && ok "lint reports a tag it could not read" || bad "lint was silent about an unreadable tag (out: $out)"
jout="$("$TMB" lint "$la" --json 2>/dev/null)"
printf '%s' "$jout" | grep -q '"unreadable":1' && ok "lint --json counts the unreadable tag" || bad "lint --json unreadable count (got: $jout)"
rm -f "$la"

# prove reads an html link's opening tag with the same rule: every attribute is markup, the label is text
pt="$fix/pt.html"
printf '%s\n' '<p>see <a data-href="https://hint.test/old" href="https://ok.test/old" title="a > old tip">https://ok.test/old</a> now.</p>' > "$pt"
git -C "$fix" add pt.html; git -C "$fix" commit -qm ptags
printf '%s\n' '<p>see <a data-href="https://hint.test/new" href="https://ok.test/new" title="a > new tip">https://ok.test/new</a> now.</p>' > "$pt"
"$TMB" prove "$pt" >/dev/null 2>&1 && ok "prove passes when only attributes and the shown url of a link change" || bad "prove read an attribute after a > as visible text"
printf '%s\n' '<p>see <a data-href="https://hint.test/old" href="https://ok.test/old" title="a > old tip">the docs</a> now.</p>' > "$pt"
"$TMB" prove "$pt" >/dev/null 2>&1 && bad "prove passed a changed label behind a > in an attribute" || ok "prove fails when the label of such a link changes"
# a link whose opening tag cannot be read is compared as written: nothing in it may change
printf '%s\n' '<p>see <a href="https://ok.test/old title=x>the docs</a> now.</p>' > "$pt"
git -C "$fix" add pt.html; git -C "$fix" commit -qm ptags2
"$TMB" prove "$pt" HEAD >/dev/null 2>&1 && ok "prove passes an unreadable tag that did not change" || bad "prove failed an unchanged file"
printf '%s\n' '<p>see <a href="https://ok.test/new title=x>the docs</a> now.</p>' > "$pt"
"$TMB" prove "$pt" >/dev/null 2>&1 && bad "prove passed a change inside a tag it cannot read" || ok "prove fails on a change inside a tag it cannot read"
git -C "$fix" checkout -q pt.html
# insert still treats the label of such links as taken
printf '%s\n' '<p><a href="https://ok.test" title="a > raft">raft notes</a> and <a href="https://ok.test title=x>raft paper</a> on raft.</p>' > "$pt"
tmbs insert "$pt" raft https://ok.test/raft >/dev/null 2>&1
same "$pt" '<p><a href="https://ok.test" title="a > raft">raft notes</a> and <a href="https://ok.test title=x>raft paper</a> on <a href="https://ok.test/raft">raft</a>.</p>' && ok "insert skips links whose opening tag holds a > or an unclosed quote" || bad "insert wrote inside an existing link (got: $(cat "$pt"))"
git -C "$fix" checkout -q pt.html

# ---- text inside an html tag is never markdown: an attribute value that looks like a link is not one ----
ma="$fix/ma.html"
mas='<a href="https://real.test" title="[https://old.test](https://hint.test)">the docs</a>'
printf '%s\n' "$mas" > "$ma"
"$TMB" lint "$ma" >/dev/null 2>&1 && ok "lint does not read a markdown link inside an attribute" || bad "lint read an attribute value as a markdown link"
jout="$("$TMB" lint "$ma" --fix --json 2>/dev/null)"
same "$ma" "$mas" && ok "lint --fix leaves an attribute value that looks like a markdown link alone" || bad "lint --fix rewrote an attribute value (got: $(cat "$ma"))"
printf '%s' "$jout" | grep -q '"fixed":0' && ok "lint --fix reports nothing fixed inside an attribute" || bad "lint --fix counted a fix inside an attribute (got: $jout)"
# the same in a markdown file, next to a real half-fix that still gets repaired
printf '%s\n' 'see <img src="x.png" alt="[https://old.test](https://hint.test)"> and [https://old.test](https://real.test).' > "$fix/mb.md"
"$TMB" lint "$fix/mb.md" --fix >/dev/null 2>&1
same "$fix/mb.md" 'see <img src="x.png" alt="[https://old.test](https://hint.test)"> and [https://real.test](https://real.test).' && ok "lint --fix repairs the real link and skips the one inside a tag" || bad "lint --fix tag skip in markdown (got: $(cat "$fix/mb.md"))"
rm -f "$fix/mb.md"
# prove: a tag is compared as written, so link-shaped text inside an attribute is not reduced away
printf '%s\n' '<p data-x="[t](https://old.test)">words</p>' > "$ma"
git -C "$fix" add ma.html; git -C "$fix" commit -qm ma
printf '%s\n' '<p data-x="[t](https://new.test)">words</p>' > "$ma"
"$TMB" prove "$ma" >/dev/null 2>&1 && bad "prove read link-shaped text inside an attribute as a markdown link" || ok "prove fails when link-shaped text inside an attribute changes"
git -C "$fix" checkout -q ma.html

# prove and lint agree on what a readable link is: when lint counts a link as unreadable, prove compares it
# as written, so a changed href inside it fails
pu="$fix/pu.html"; n=0
for open in '<a href="https://old.test" title=>' '<a href="https://old.test" =broken>' '<a href="https://old.test" data-note=bad<foo>'; do
  n=$((n+1))
  printf '%s\n' "${open}docs</a>" > "$pu"
  git -C "$fix" add pu.html; git -C "$fix" commit -qm "pu$n"
  "$TMB" lint "$pu" --json 2>/dev/null | grep -q '"unreadable":1' && ok "lint counts unreadable link $n" || bad "lint should count link $n as unreadable: $open"
  "$TMB" prove "$pu" HEAD >/dev/null 2>&1 && ok "prove passes unreadable link $n when nothing changed" || bad "prove failed unchanged unreadable link $n"
  perl -i -pe 's#old.test#new.test#' "$pu"
  "$TMB" prove "$pu" >/dev/null 2>&1 && bad "prove passed a changed href in unreadable link $n: $open" || ok "prove fails on a changed href in unreadable link $n"
  git -C "$fix" checkout -q pu.html
done

# lint --fix keeps the spaces around a url label: only the url changes, so prove still passes
pd="$fix/pd.html"
printf '%s\n' '<a href="https://real.test" title="hello"> https://old.test </a>' > "$pd"
printf '%s\n' 'see [ https://old.test ](https://real.test) here.' > "$fix/pd.md"
git -C "$fix" add pd.html pd.md; git -C "$fix" commit -qm padded
"$TMB" lint "$pd" --fix >/dev/null 2>&1; "$TMB" lint "$fix/pd.md" --fix >/dev/null 2>&1
same "$pd" '<a href="https://real.test" title="hello"> https://real.test </a>' && ok "lint --fix keeps the padding of an html url label" || bad "lint --fix dropped html label padding (got: $(cat "$pd"))"
same "$fix/pd.md" 'see [ https://real.test ](https://real.test) here.' && ok "lint --fix keeps the padding of a markdown url label" || bad "lint --fix dropped markdown label padding (got: $(cat "$fix/pd.md"))"
{ "$TMB" lint "$pd" >/dev/null 2>&1 && "$TMB" lint "$fix/pd.md" >/dev/null 2>&1; } && ok "padded labels are clean after --fix" || bad "padded labels still flagged after --fix"
{ "$TMB" prove "$pd" >/dev/null 2>&1 && "$TMB" prove "$fix/pd.md" >/dev/null 2>&1; } && ok "prove passes after --fix on padded labels" || bad "prove failed after --fix on a padded label"
git -C "$fix" checkout -q pd.html pd.md

echo "# done. failures: $fails"
[ "$fails" -eq 0 ]
