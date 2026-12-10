Closes #

### What changed and why

### How it was checked
<!-- Tests run, and what you clicked through in the window. -->

### Screenshots
<!-- For anything visible. Also on a wide window if the layout changed. -->

### Checklist
- [ ] One issue, one change
- [ ] `npm run build` and `cargo test --release --workspace` pass in `app/`; Lua specs pass if `src/Ext/` changed
- [ ] Upstream files untouched, or changed by small hooks only
- [ ] A wrong-number fix: the issue shows the game's number, a maintainer agreed on the issue, upstream lines are marked `-- Path of Slop #<issue>`, and a `TestSlopFix*` spec fails without the fix
- [ ] No files from the game committed; new dependencies have permissive licences
- [ ] `app/README.md` or `FORK.md` updated if behaviour changed
- [ ] I read the whole diff myself
