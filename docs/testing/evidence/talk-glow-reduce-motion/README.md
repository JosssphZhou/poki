# Talk animations: live Reduce Motion changes

These are unmodified UIHostingController render captures from the production drawing content on iPhone 18 Pro Test, iOS 27.3. A black fixture background isolates each effect; these are not complete chat screenshots or a real voice call. The bars are enlarged in the fixture to make their movement visible.

Each regression mounts the component, verifies it animates, changes its Reduce Motion input without remounting, waits two seconds for an existing interpolation to finish, and compares captures one second apart. It then disables Reduce Motion and verifies animation resumes. The production wrappers read the system environment and pass that value to the same content.

- `before-first.png` and `after-first.png`: representative glow captures after enabling Reduce Motion, before and after the fix.
- `bars-before.png` and `bars-after.png`: representative bar captures after enabling Reduce Motion, before and after the fix.

Each old-behavior run includes only the behavior-preserving wrapper/content extraction needed by the fixture. Each fails the stationary-frame assertion. The final run passes both regressions, including byte-identical stationary PNG pairs; one representative frame per component and version is included here.

No real system Settings interaction, physical iPhone, Low Power Mode transition, performance profiling, or live microphone/network session was tested. Colors are unchanged and the fixture uses the same black background in both runs, so separate light-mode captures would not add a distinct rendering path.
