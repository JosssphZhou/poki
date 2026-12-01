# Custom connector retry identity

The Add Custom Connector form previously created a new descriptor ID each time
Connect was pressed. After an unsuccessful sign-in, correcting the form and
retrying added another descriptor rather than updating the first attempt.

A value-type draft now owns one ID for the whole two-step form. The registry
replaces a saved descriptor with that ID. Separate drafts keep separate IDs even
when their names and server URLs are identical.

## Regression and screenshots

The app-hosted regression uses a UUID-owned preferences suite and constructs the
same draft twice through the production factory. It verifies stable identity,
replacement of corrected settings, and persistence after reopening the store. A
control verifies separate drafts on the same server remain distinct.

Restoring the old per-attempt ID generation and append-only save produces four
failed assertions. The fixed tests and eight existing connector tests pass:
10 tests, zero failures, on iPhone Simulator with iOS 27.3.

The screenshots render the actual ConnectorsView with the isolated test registry
in a temporary hosting window. They show the repeated-save result, rather than a
real OAuth failure. No account, secret, network service or physical iPhone is used.
The original window is restored afterward.

| Appearance | Before | After |
|---|---|---|
| Light | ![Duplicate descriptors](before-light.png) | ![One corrected descriptor](after-light.png) |
| Dark | ![Duplicate descriptors](before-dark.png) | ![One corrected descriptor](after-dark.png) |

Additional source-audit validation on the same Simulator passed 32 existing tests:
21 CustomModelDiscoveryTests, six SSERepairTests and five TextAttachmentTests.
That is fixture coverage, not actual provider, Photos, Files or camera acceptance.

Full repository Node suite:408tests,402passed,3failed,3skipped. The failures are the existing Codex Voice host-tool fixture, notification decision fixture, and update-finish recovery fixture, covered separately by PRs#829,#831and#850. No Node source changed.
