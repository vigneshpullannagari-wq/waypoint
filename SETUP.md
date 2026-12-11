# Waypoint: setup on iOS 27 (no computer needed day to day)

You do this once. After it, everything happens on the iPhone.

| Step | Where | Time |
|---|---|---|
| 1. Turn on Developer Mode | iPhone | 2 min |
| 2. Install LocalDevVPN | iPhone (App Store) | 1 min |
| 3. Install SideStore | Mac, **one time only** | 15 min |
| 4. Put this code on GitHub and build the app | Any browser | 10 min |
| 5. Install Waypoint with SideStore | iPhone | 2 min |
| 6. Pair Waypoint on the iPhone | iPhone | 2 min |

---

## 1. Developer Mode

Settings → Privacy & Security → **Developer Mode** → On → restart → confirm **Turn On**.

(If you don't see the switch, it appears after a developer app is installed. Do it after step 3.)

## 2. LocalDevVPN

Install **LocalDevVPN** from the App Store. It creates a private tunnel *inside* your phone (nothing goes to the internet). SideStore and Waypoint both need it switched on.

## 3. SideStore (the only step that needs the Mac)

SideStore installs apps that aren't on the App Store and keeps them from expiring.

1. On the Mac, download **iloader** from the SideStore website (sidestore.io).
2. Plug in the iPhone, unlock it, tap **Trust**.
3. In iloader sign in with your Apple ID, pick your iPhone, choose **SideStore (Stable)**, install.
4. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID.
5. Open LocalDevVPN → **Connect**. Open SideStore and sign in with the same Apple ID.

From now on the Mac is not needed.

## 4. Build the app on GitHub (free)

GitHub builds the app on its own Mac machines, so yours isn't needed.

1. Make a free account at github.com.
2. Create a new **private** repository called `waypoint` (no README).
3. Upload this folder's contents (on a computer: **Add file → Upload files**, drag everything in).
   - Hidden folder: the `.github` folder is hidden on Mac. Press **Cmd + Shift + .** in Finder to show it, and make sure it gets uploaded.
   - If it didn't upload: **Add file → Create new file**, name it `.github/workflows/build-ipa.yml`, and paste in the contents of that file.
   - Or skip this step entirely: create the empty repo and ask Claude to push the code into it for you.
4. Go to the **Actions** tab → **Build IPA** → **Run workflow**. Takes about 5–10 minutes.
5. When it's green, open **Releases → Latest build** and download **Waypoint.ipa**. Open that page on your iPhone in Safari so the file lands in Files.

The build checks the fingerprint of the location library before using it, and prints the fingerprint of the finished app (`Waypoint.ipa.sha256`) so you can compare later.

## 5. Install with SideStore

**Easiest (gets updates automatically):** in SideStore go to **Sources → +** and add:

```
https://raw.githubusercontent.com/vigneshpullannagari-wq/waypoint/main/source.json
```

Then open **Browse**, find **Waypoint** and tap **Free / Install**. New versions show up under **My Apps → Updates**.

**Or by file:**

1. Make sure LocalDevVPN is connected.
2. SideStore → **My Apps** → **+** → pick `Waypoint.ipa` from Files.

SideStore signs it with your own Apple ID. Free Apple IDs: apps last 7 days. **Open SideStore about once a week and tap Refresh All** (or let it refresh in the background), with LocalDevVPN connected.

## 6. Pair Waypoint (on the phone, no computer)

1. Open Waypoint → it walks you through setup. Or later: **Settings → Pair on this iPhone → Start pairing**.
2. Allow **Local Network** (and Location / Notifications when asked).
3. Leave Waypoint open. Go to Settings → Privacy & Security → Developer Mode → **Pair with Host**.
4. Pick the computer named **Locus** (that's Waypoint's pairing name) → **Pair**.
5. Enter your iPhone passcode, then type the **6-digit code** Waypoint shows.

Done. The pairing is saved on the phone.

---

## Using it

- **LocalDevVPN must be on.** If it's off, a yellow "LocalDevVPN is off · Turn on" bar appears under the search bar.
- **The dot in the search bar** shows the state: grey = real location, green = spoofing, teal = locked, yellow = connecting, red = connection lost.
- **Teleport:** tap the map (or search / paste coordinates) → **Teleport here**.
- **Saved places:** tap ☆ on a pin to save it with a name. It appears as a chip on the home card; tap it, then confirm.
- **Walk there / Drive there:** on a pin, tap one and you travel there along roads. Pause anytime. If a place is off the road network (inside a campus, a field), Waypoint joins the nearest road and walks the last short bit; it only goes in a straight line if there's no road within about 2 km. Driving behaves like real traffic: up to 120 km/h on long straight roads (highways, ORR), and in the city it speeds up and slows down by itself, gets stuck in jams, waits at signals and brakes for turns, and shows the live speed and what's happening ("Slow traffic", "Waiting at a signal"…). Walking varies gently, with short waits to cross.
- **Lock:** while spoofing, tap 🔓. Nothing else can move you until you tap it again (or Stop). Locking during a drive or walk keeps the trip going. If the connection drops, opening Waypoint puts you back at your last locked spot.
- **Stop & return to real location** ends everything.
- **The bottom card folds** into a slim bar to give the map more room. Tap it (or swipe up) to open; tap the handle (or swipe down) to fold. It opens by itself when you drop a pin.
- **Tabs** at the bottom: **Places** (saved + recent), **Route**, **Traffic**, **Settings**. **Traffic** sets how busy the roads are: Empty roads (~45 km/h in town), Light (~35), Normal (~25) or Heavy rush hour (~10), with more or fewer signals and jams. Walking pace follows it too.
- **Route:** type a place or address in **From** and **To** (or pick current location, a saved place, or the dropped pin). The route is found automatically; tap **Start**.
- **Asking first:** tapping a saved place just shows it on the map. When you tap Teleport here, Walk there or Drive there, the card asks you to confirm. Turn this off in Settings → Ask before teleporting or travelling.
- **No Wi-Fi?** Waypoint asks you to turn off Mobile Data for a few seconds while it connects, then says when to turn it back on.

## Expiry (free Apple ID)

Installs from iloader stop opening after **7 days** ("Waypoint is not available"). The exact date is in **Settings → About → Install**. Reinstall the same Waypoint.ipa with iloader to reset it to 7 days (saved places and pairing stay, as long as you don't delete the app first). Installing through SideStore instead lets it refresh on the phone.

## If something goes wrong

| Problem | Fix |
|---|---|
| "Could not open the developer tunnel" | Connect LocalDevVPN, then use Wi-Fi or turn Mobile Data off for a moment, and try again. |
| "Could not read the RPPairing file" | Settings → Remove pairing file → pair again (step 6). |
| Waypoint won't open after a week | SideStore → Refresh All (LocalDevVPN on). |
| Spoof stops when the phone locks for long | Keep Waypoint in the background (don't swipe it away). It re-sends the location and reconnects on its own. |
| Pokémon GO says it can't detect location | That game blocks this method on purpose. Not fixable here. |
| After an iOS update SideStore can't refresh | Wait for a SideStore update before updating iOS next time. |
