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
- **An open prompt can stay after a cancel.** On KDE with xdg-desktop-portal
  1.21.1, the prompt stays until the user answers it, even if the app exits.
  Other portal calls can wait until then. Ask only when the user expects it.
- **Check `Position.accuracy`.** Many computers have no GPS, and a position can
  be off by many kilometers.
- `getLastKnownPosition` returns null, and `getLocationAccuracy` returns
  `unknown`. The settings methods return false. `getServiceStatusStream` is
  not implemented.
