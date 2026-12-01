## Summary

Describe the problem and the scope of this change.

## Verification

- [ ] `Scripts/check-source.py`
- [ ] `Scripts/test.sh`
- [ ] `Scripts/build.sh` and isolated `--self-check`, if applicable
- [ ] UI or Finder behavior was verified manually, if applicable

## Safety and compatibility

- [ ] SVN execution does not use a shell
- [ ] Selected paths remain inside their registered working-copy root
- [ ] The Finder extension performs no SVN, network or credential work
- [ ] Logs, fixtures and screenshots contain no private data
- [ ] User-facing changes are reflected in both READMEs
