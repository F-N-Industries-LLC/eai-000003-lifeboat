# Launch-post checklist

Work through this before each post. It is short on purpose.

## Before the first post

- [ ] The repository is public, and every link in the drafts opens
      (https://github.com/F-N-Industries-LLC/eai-000003-lifeboat). The repository is private at the
      time of writing.
- [ ] README.md renders on GitHub: hero image, the animated GIF, the gallery, the mermaid diagram.
- [ ] A GitHub release exists with `Lifeboat.dmg` (from `apple/scripts/package.sh`) and the
      extension zip (from `npm run package`), or the drafts are edited to say "build from source".
- [ ] Download the DMG on a second Mac and walk through the Gatekeeper steps the README gives, so
      the instructions match what people will see.
- [ ] Load `extension/dist/chrome` unpacked in a fresh Chrome profile and click through the side
      panel once.
- [ ] Recheck Dia's current feature list before repeating the "missing in Dia" point; edit or drop it
      if it is out of date.
- [ ] Recheck the date and facts about Arc's shutdown.
- [ ] Decide who answers comments, and keep the first three to four hours free.

## For each subreddit

- [ ] Read the current rules, sidebar and pinned posts; follow their format and flair over the
      draft. If self-promotion is restricted, message the moderators first.
- [ ] Post from an account that takes part there; do not cross-post the same text to every
      subreddit on the same day.
- [ ] Attach the images in the order the draft gives. Check each renders in the preview.
- [ ] Post the prepared first comment straight away.
- [ ] No hype words, no emoji runs, no vote requests, no "DM me". Say it is free and open source, and
      say what does not work yet.
- [ ] Never ask people to send their Arc sidebar file, backup or diagnostics containing browsing
      data. Ask them to describe the problem in an issue instead.

## After

- [ ] Turn recurring questions into README or FAQ text.
- [ ] Turn every import problem reported into a synthetic fixture in `shared/fixtures/arc`.
- [ ] Note which subreddit rules applied, for next time.
