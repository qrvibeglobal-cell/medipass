VUKA VER.1.0.19 — PERSISTENT PROFILES / ROLE LOGOS / SHARED STAGE INVITES
========================================================

PACKAGE CONTENTS
----------------
index.html                         Main complete application
VUKA_V1_FINAL.html                 Same complete application source
manifest.webmanifest               Static Passenger fallback manifest
sw.js                              Versioned app-shell service worker
logo.png                              Passenger brand logo
driver-logo.png                       VUKA Driver brand logo
lead-logo.png                         VUKA Lead brand logo
icons/                                Passenger PWA fallback icons
SUPABASE_SETUP.sql                 Initial database schema (new projects only)
ENTRY_FLOW_MIGRATION.sql           Passwordless/anonymous entry and registration RPCs
PASSENGER_EXPERIENCE_MIGRATION.sql Passenger safety contact and trip coordinates
VUKA_V1_FINAL_MIGRATION.sql        Driver workspace and ledger migrations
VUKA_SMART_METER_MIGRATION.sql     Destination-free GPS smart-meter RPCs
VUKA_DRIVER_STAGE_INVITE_MIGRATION.sql Driver stage invite-code join RPC
VUKA_STAGE_INVITE_AUTO_VERIFY_V1_19.sql Auto-verify and roster-link invite RPC

URL ROUTING — STRICT PRIORITY
-----------------------------
/                  Passenger VUKA
/?mode=driver      VUKA Driver
/?mode=chairman    VUKA Lead
The URL is the only launch-mode authority. The app no longer reads or writes a
last-workspace preference. Role-specific authenticated sessions remain stored
separately in IndexedDB and are restored only when their matching URL is opened.

DYNAMIC PWA INSTALL IDENTITY
----------------------------
At startup JavaScript creates a URL-specific manifest:
Passenger: name VUKA, start_url /
Driver:    name VUKA Driver, start_url /?mode=driver
Chairman:  name VUKA Lead, start_url /?mode=chairman
On Android Chrome, install each app while its matching URL is open. On iPhone,
open each exact URL in Safari and use Share > Add to Home Screen; iOS controls
home-screen web clip behavior and may differ from Chrome's manifest behavior.

FIRST REGISTRATION
------------------
Driver registration asks for Full Name, Bike Number, Phone Number and optional
Stage Invite Code. Driver ID and QR are issued by the VUKA registration RPC.
Chairman registration asks for Chairman Name, Stage Name and Phone Number; a
unique stage invite code is generated automatically after successful creation.
New drivers normally remain Pending until approved by their stage Chairman.
Reset Profile signs out and clears the local role session on this device; it does
not delete existing cloud rides, ledger entries, stage data or driver records.

SUPABASE SQL ORDER
------------------
For a brand-new project, run:
  1. SUPABASE_SETUP.sql
  2. ENTRY_FLOW_MIGRATION.sql
  3. PASSENGER_EXPERIENCE_MIGRATION.sql
  4. VUKA_V1_FINAL_MIGRATION.sql
  5. VUKA_SMART_METER_MIGRATION.sql
  6. VUKA_DRIVER_STAGE_INVITE_MIGRATION.sql
For an existing VUKA project, do not rerun the initial setup. Run the new
VUKA_DRIVER_STAGE_INVITE_MIGRATION.sql once if drivers should join a stage by
entering its invite code at registration. Only run prior migrations that have
not already been applied.

DEPLOY TO VERCEL
----------------
1. Extract this ZIP.
2. Upload ALL contents inside vuka-ver-1.0-final to the ROOT of the GitHub repo.
   Keep index.html, manifest.webmanifest and sw.js at the repository root.
3. Let Vercel deploy the repository.
4. For each PWA install, open its matching URL first, then install it separately.
5. After deployment, fully close/reopen an installed app. The new service-worker
   cache key is vuka-v1-0-17-route-pwa-registration-i18n.

LANGUAGE
--------
EN/SW is an in-app language switch. The UI changes immediately and the setting
is persisted to the authenticated VUKA profile when cloud access is available.
A language selected on a registration screen is also saved after account setup.

SECURITY / OFFLINE
------------------
The browser uses the public/publishable Supabase key only; never place a
service_role key in the HTML. The Service Worker caches the static app shell,
not operational records. Driver/stage registration, invite verification and
live QR verification require internet access. Offline UI is a clearly marked
local/demo fallback and does not represent cloud registration or verification.


VUKA VER.1.0.18 — REAL GPS SMART METER
- Removed all passenger smart-meter distance simulation code.
- Live metered rides require online Supabase driver verification and a valid Kenya GPS fix.
- Distance is accumulated only from navigator.geolocation.watchPosition Haversine segments.
- Fare is KES 50 + KES 35 per GPS kilometre (rounded up to whole KES); elapsed time is display-only.
- Added VUKA SMART METER · GPS LIVE and Direct payment to driver · 0% commission statuses.
- Tightened independent FROM/TO fare-chip matching to prevent Kilimani/Yaya Centre overlap.
- Added compact Swahili layout fit rules.
- Run VUKA_SMART_METER_GPS_FARE_V1_18.sql once in Supabase after the previous smart-meter migration.


VUKA VER.1.0.19 UPDATE
- URL query mode remains the sole workspace selector.
- Driver and Chairman profile snapshots persist in localStorage for same-device automatic workspace restore.
- All same-origin role URLs share the vuka_shared_db localStorage roster cache.
- Valid stage invite codes set driver verification_status to active and attach them to the Chairman roster.
- Use VUKA_STAGE_INVITE_AUTO_VERIFY_V1_19.sql once in Supabase.
- Passenger / Driver / Lead logo assets are logo.png, driver-logo.png, lead-logo.png.
- Dynamic manifest and apple-touch-icon switch using the URL mode.
- Driver ID card logo is constrained to 36x36px; icons are 20x20 outline SVGs.
- Eco Mode is OFF on app launch.


PERSISTENT WORKSPACE PROFILES
-----------------------------
Driver and Chairman profile snapshots are stored in localStorage under
vuka.profile.driver / vuka.profile.chairman. Same-origin Stage roster sharing
uses vuka_shared_db. Supabase authentication tokens remain in IndexedDB. The
URL query parameter is always the launch-mode authority; local profiles never
change / into Driver or Chairman. The visible Log out control clears the
current role's local profile and returns to that role's registration form.

ROLE BRANDING
-------------
Passenger uses logo.png, Driver uses driver-logo.png and Chairman uses
lead-logo.png. The dynamic manifest, Apple touch icon and header logo are
selected from the exact URL mode.

STAGE INVITE VERIFICATION
-------------------------
Run VUKA_STAGE_INVITE_AUTO_VERIFY_V1_19.sql once after the existing schema
when using cloud stage invitation. A valid invite links a driver to the stage
and marks the stage membership active; this is not a government identity check.
Local vuka_shared_db fallback works only in the same browser profile/device
and does not synchronize local-only test records to other devices.


VUKA VER.1.0.20 — DRIVER / LEAD LAYOUT & STAGE INVITE FIX
1. Restored the OFFICIAL DRIVER ID to a fixed dark navy pass in both the tab and modal.
2. Fixed Driver Operations / Ledger / ID & Proof and Lead Stage tabs to a single fixed bottom row with safe-area spacing.
3. Driver registration now checks the shared same-origin vuka_shared_db first, then confirms via the Supabase RPC.
4. Lead Stage roster merges same-origin verified Driver registrations while cloud sync is pending.
5. Run VUKA_STAGE_INVITE_AUTO_VERIFY_V1_20.sql in Supabase SQL Editor after the main VUKA schema.
This invite verification represents stage membership approval, not government identity verification.

VUKA Ver.1.0.21 update:
- Restored the dark OFFICIAL DRIVER ID card styling and constrained the card logo.
- Fixed Driver and Lead bottom navigation to stay in a single fixed row at the bottom.
- Updated the service-worker cache version so the new interface is fetched after deployment.


VUKA Ver.1.0.22 visual update: Official Driver ID is now a flat, square-corner dark identity panel with no decorative wave or card silhouette. QR and text layout are explicitly constrained for narrow screens.


VUKA VER.1.0.23 — STRUCTURAL DRIVER ID / FIXED WORKSPACE NAV
- Replaced legacy VUKA ID-card markup with a new driver-id-flat-panel component. No wave SVG, no card radius, no card shadow.
- The panel is a square-edged deep-navy identity area with fixed 36px Driver logo, white text, QR, stage and status.
- Driver and Lead navigation is mounted into #workspace-tab-root directly under body, outside #main and page scrollers.
- Service Worker cache is vuka-ver-1-0-23-driver-id-nav-structural and removes older vuka caches on activation.
- index.html and VUKA_V1_FINAL.html are identical.
