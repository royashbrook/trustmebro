'use strict';
// test-only stand-in for the global fetch, loaded with `node --require`, so the suite never needs the
// network. the host name picks the answer:
//   dead.test   -> 404
//   moved.test  -> 200, but landing on a different url (a redirect that was followed)
//   down.test   -> no response at all (fetch throws)
//   anything else -> 200 at the url asked for
globalThis.fetch = async (input) => {
  const url = String(input);
  const host = new URL(url).hostname;
  if (host === 'down.test') throw new Error('stub: no network');
  if (host === 'dead.test') return { status: 404, url, body: null };
  if (host === 'moved.test') return { status: 200, url: 'https://landing.test/home', body: null };
  return { status: 200, url, body: null };
};
