import 'package:mornye/services/player_page/page_rules.dart';

/// Keeps advertisements out of Spotify's web player. One that comes all the
/// same is silent, see `SpotifyConnect`.
const spotifyPageRules = PageRules(
  account: 'spotify',
  blocked: [
    ...advertHosts,
    'adeventtracker.spotify.com',
    'ads-fa.spotify.com',
    'analytics.spotify.com',
    'pixel.spotify.com',
    'pixel-static.spotify.com',
    'spotify.com/ad-logic/',
    'spotify.com/ads/',
  ],
  script: '$hushScript$_skipAdverts',
  sites: ['https://open.spotify.com'],
);

/// Spotify tells its player which songs come and how one leads to the next.
/// Where the way leads through advertisements this goes on to the song after
/// them. The plan comes in answers and in messages, which are read by the two
/// functions this looks over the shoulder of.
const _skipAdverts = r'''
(() => {
  const isAdvert = (track) => {
    const about = (track && track.metadata) || {};
    return !!track && (
      track.content_type === 'AD' ||
      String(about.uri || '').startsWith('spotify:ad:') ||
      String(about.is_advertisement) === 'true' ||
      !!about.ad_id
    );
  };
  const straighten = (plan) => {
    if (!plan || !Array.isArray(plan.states) || !Array.isArray(plan.tracks)) return;
    const next = (index) => {
      const state = plan.states[index];
      return state && state.transitions && state.transitions.advance;
    };
    const advert = (step) => {
      const state = plan.states[step.state_index];
      return !!state && isAdvert(plan.tracks[state.track]);
    };
    plan.states.forEach((state, index) => {
      const first = next(index);
      let step = first;
      for (let left = plan.states.length; step && advert(step) && left > 0; left--) {
        step = next(step.state_index);
      }
      if (step && step !== first && !advert(step)) state.transitions.advance = step;
    });
  };
  const read = (value) => {
    try {
      if (value && typeof value === 'object') {
        straighten(value.state_machine);
        if (Array.isArray(value.payloads)) {
          value.payloads.forEach((part) => part && straighten(part.state_machine));
        }
      }
    } catch (_) { /* Then it stays as it is. */ }
    return value;
  };
  const parse = JSON.parse;
  JSON.parse = function () { return read(parse.apply(this, arguments)); };
  const json = Response.prototype.json;
  Response.prototype.json = function () { return json.apply(this, arguments).then(read); };
})();
''';
