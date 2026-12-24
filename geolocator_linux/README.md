# geolocator_linux

The Linux implementation of `geolocator`. It uses the
[Location portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Location.html),
which works for sandboxed and unsandboxed apps.

- **There may be no prompt.** The portal asks the user only for sandboxed apps,
  such as a Flatpak. It lets unsandboxed apps through. If your app must ask
  first, ask in the app.
- **`checkPermission` returns `unableToDetermine`.** The portal cannot report
  permission without a request that can prompt.
- **`requestPermission` returns `deniedForever` after a refusal.** The portal
  saves the answer and does not ask again.
- **`isLocationServiceEnabled` returns false** if location is off or if there is
  no Location portal. It never prompts.
- **`timeLimit` starts after the user answers the prompt.**
- **Check `Position.accuracy`.** Many computers have no GPS, and a position can
  be off by many kilometers.
- `getLastKnownPosition` returns null, and `getLocationAccuracy` returns
  `unknown`. The settings methods return false. `getServiceStatusStream` is
  not implemented.
