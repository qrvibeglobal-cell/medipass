# MediPass — Git / Vercel starter project

This repository contains the first deployable MediPass stage: a Next.js 14 App Router application, Supabase guest authentication, the medication-record home screen, and basic PWA shell files.

## Included in this ZIP

- `app/` — Next.js layout, global styles, PWA registration, and home screen
- `lib/supabase.ts` — Supabase client and UUID-based guest account helpers
- `public/` — PWA manifest, service worker, offline page, and app icon
- `package.json` — project dependencies and commands
- `.env.example` — environment-variable template

## 1. Install and run locally

Use Node.js 18.17 or newer. Extract this ZIP, open a terminal in the extracted `medipass-git-upload` folder, then run:

```bash
npm install
npm run dev
```

Open `http://localhost:3000`.

## 2. Supabase configuration

The database SQL should already have been run in the Supabase SQL Editor.

In Supabase Authentication settings, enable the Email provider and turn **Confirm email** off for this guest-account prototype. The app generates a synthetic `.invalid` email address from the recovery UUID; it does not ask for a real email address.

For local development, copy `.env.example` to `.env.local`. The values are already the public project URL and publishable key supplied for this project. Do not put a Supabase `service_role` key in a browser environment or commit it to Git.

## 3. Upload to GitHub

1. Create a new empty GitHub repository named `medipass` (or another name you prefer).
2. Extract this ZIP.
3. Upload the contents of the `medipass-git-upload` folder to the repository root. Do not upload the parent ZIP file itself.
4. Commit the files to the `main` branch.

The `.gitignore` excludes `.env.local`, `node_modules`, `.next`, and Vercel build files.

## 4. Deploy with Vercel

1. Sign in to Vercel and choose **Add New → Project**.
2. Import the GitHub repository.
3. Keep the detected Next.js framework preset and default build command (`npm run build`).
4. In **Environment Variables**, add:
   - `NEXT_PUBLIC_SUPABASE_URL` = `https://mmuaiwrtdgbcztieulpz.supabase.co`
   - `NEXT_PUBLIC_SUPABASE_ANON_KEY` = the supplied `sb_publishable_...` key
5. Deploy.

After a successful deployment, open the HTTPS URL on a phone. In iPhone Safari use **Share → Add to Home Screen**. On Android Chrome use **Install app** or **Add to Home screen**.

## Current implementation scope

This ZIP is the initial deployable stage, not the full MediPass MVP. It includes the home screen, guest login helper, medication list retrieval, a simple daily check-in timestamp, exact-name / ingredient-key duplicate screening, language toggle, and PWA shell. The `/add`, `/share`, `/view/[token]`, `/pharmacy`, and `/api/scan-med` features have not yet been implemented in this package. Their navigation links are present on the home screen but those routes will not work until the next development stage is added.

The current offline support caches the application shell only. It deliberately does not cache medication records or allergy data. Therefore, records require an internet connection in this stage.

## Important security and medical limitations

- The recovery UUID is a bearer credential: anyone who obtains it can sign in to that guest account. Keep it private and store a backup securely.
- The Supabase publishable key is intended for client-side use. Database access must remain protected by Row Level Security.
- This prototype only flags exact duplicate medication names or matching manually supplied ingredient keys. It does not perform validated drug-interaction analysis or allergy-to-ingredient matching.
- MediPass is a personal medication log tool, not a medical device or clinical decision-support system. Do not rely on it to decide whether to start, stop, or change medication.
