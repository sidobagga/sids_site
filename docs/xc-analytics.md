# XC feature analytics

`/xc` uses the existing `@vercel/analytics` integration in the root layout. No keys, new services, or persistent visitor identifiers are added. Events start collecting only after this change is deployed; history cannot be backfilled.

## Event contract

| Event | When | Properties |
| --- | --- | --- |
| `xc_page_loaded` | Archive home or runner/team/race content successfully loads | `page`: home/runner/team/race; `discipline`: xc/road for races, all otherwise |
| `xc_search_started` | A search input changes from empty/whitespace to nonempty | `placement`: hero/header |
| `xc_search_results` | A focused, loaded search settles for 500 ms | `placement`; `has_results`: boolean |
| `xc_search_selected` | A suggestion is selected with mouse or Enter | `placement`; `result_type`: runner/team/race |
| `xc_navigation` | A discovery or cross-entity link is clicked | `source`: example/recent_races/runner_results/team_roster/race_results; `destination`: runner/team/race |
| `xc_discipline_changed` | A different discipline is selected | `page`: home/team; `discipline`: xc/road |
| `xc_roster_sorted` | A roster sort heading is clicked | `column`: name/rating/xcRaceCount/roadRaceCount/status/age; `direction`: asc/desc |
| `xc_equivalences_toggled` | Runner 5K equivalences are toggled | `enabled`: boolean |
| `xc_source_clicked` | The official-results link is clicked | `discipline`: xc/road |

Each event has at most two flat, low-cardinality properties. Custom payloads exclude queries, names, entity IDs, external URLs, and personal identifiers. Vercel's normal page-view URL collection is unchanged.

## Reading the data

In the project's **Analytics** page, use the **Events** panel to select an event and inspect its properties. See [Vercel's custom-event documentation](https://vercel.com/docs/analytics/custom-events).

- Discovery: compare loaded home traffic, search starts/selections, and recent-race/example clicks.
- Search quality: `has_results=false / all xc_search_results` is the no-results share of **settled search observations**, not users or search sessions. Fast selections can happen before a results event. Editing a nonempty query can produce another results observation without another start; clear the input to begin another start.
- Feature adoption: compare runner page loads with equivalences enabled; compare team loads with discipline changes and roster sorts.
- Exploration: inspect `xc_navigation` by source and destination; compare race loads with official-results clicks.

These are aggregate usage signals, not an ordered, user-level funnel. Clicks measure intent, not successful navigation or a successfully opened external page. Page-loaded events exclude loading/error screens and are deduplicated across effect replays and local state updates; a fresh mount or content change can count again. Automatic page views remain the traffic baseline (including arrivals that fail to load archive data).

Do not label event-count ratios as unique-user conversion or causal effects. These events do not measure cross-day retention. The archive has no route-save or GPX-download features, so no such events are fabricated.

## Verification

In local development the analytics SDK uses debug mode rather than sending production data. Check event names/properties while searching (including no matches and fast Enter selection), switching disciplines, sorting a roster twice, toggling equivalences both ways, and following discovery/source links. Confirm that typing and toggling do not emit extra `xc_page_loaded` events and that unavailable entities emit none. After production deployment, confirm ingestion separately in Analytics → Events; local handler checks do not prove dashboard ingestion.
