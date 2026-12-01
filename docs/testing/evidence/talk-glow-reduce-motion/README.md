# Talk glow: live Reduce Motion change

These are unmodified UIHostingController render captures from the production glow content on iPhone 18 Pro Test, iOS 27.3. A black test background isolates the glow; these are not complete chat screenshots or a real voice call.

The test mounts the glow, verifies it animates, changes its Reduce Motion input without remounting, waits two seconds for any existing interpolation to finish, and takes two captures one second apart. It then disables Reduce Motion and verifies animation resumes. The production wrapper reads the system environment and passes that value to this same content.

- `before-first.png` and `before-second.png`: old onAppear-only timer continues moving after the preference changes; the stationary-frame assertion fails.
- `after-first.png` and `after-second.png`: view-owned task cancels when Reduce Motion changes; the captures match byte for byte and all assertions pass.

The old-behavior run includes only the behavior-preserving environment/content extraction needed by the fixture. No real system Settings interaction, physical iPhone, Low Power Mode transition, performance profiling, or live microphone/network session was tested. Colors are unchanged and the fixture uses the same black background in both runs, so separate light-mode captures would not add a distinct rendering path.
