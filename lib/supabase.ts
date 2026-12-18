import { createClient } from "@supabase/supabase-js";
import type { User } from "@supabase/supabase-js";

const SUPABASE_URL =
  process.env.NEXT_PUBLIC_SUPABASE_URL ??
  "https://mmuaiwrtdgbcztieulpz.supabase.co";

const SUPABASE_PUBLISHABLE_KEY =
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ??
  "sb_publishable_NxlgUMZ9g0NAy3UwTDz8sA_t0TrvOaT";

export const supabase = createClient(
  SUPABASE_URL,
  SUPABASE_PUBLISHABLE_KEY,
  {
    auth: {
      autoRefreshToken: true,
      persistSession: true,
      detectSessionInUrl: true,
      storageKey: "medipass-supabase-auth"
    }
  }
);

export const GUEST_CODE_STORAGE_KEY = "medipass_guest_code";

export interface GuestSession {
  user: User;
  guestCode: string;
  createdNewAccount: boolean;
  recoveryLinked: boolean;
}

function normalizeGuestCode(code: string): string {
  return code.trim().toLowerCase();
}

function isValidGuestCode(code: string): boolean {
  const uuidRegex =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

  return uuidRegex.test(code);
}

function createSyntheticEmail(code: string): string {
  const normalizedCode = normalizeGuestCode(code);
  const emailPrefix = normalizedCode.replace(/-/g, "");
  return `${emailPrefix}@guest.medipass.invalid`;
}

async function createOrUpdateProfile(userId: string): Promise<void> {
  const { error } = await supabase
    .from("users")
    .upsert(
      { id: userId },
      { onConflict: "id" }
    );

  if (error) {
    throw new Error(
      `Could not initialize your MediPass profile: ${error.message}`
    );
  }
}

/**
 * Link a Supabase anonymous account to a deterministic, synthetic
 * email/password identity derived from the recovery UUID.
 * No real email address is requested or stored.
 *
 * Supabase Email confirmation must be disabled for this prototype.
 */
async function linkAnonymousAccount(
  guestCode: string
): Promise<User> {
  const { data, error } = await supabase.auth.updateUser({
    email: createSyntheticEmail(guestCode),
    password: guestCode,
    data: {
      account_type: "medipass_guest"
    }
  });

  if (error || !data.user) {
    throw new Error(
      error?.message ?? "Could not link the recovery UUID to this account."
    );
  }

  return data.user;
}

/**
 * Initial access:
 * 1. Generate and save a recovery UUID locally.
 * 2. Create a Supabase anonymous account (does not send an email).
 * 3. Link the anonymous account to a synthetic email/password identity
 *    so the UUID can be used to restore the account on another device.
 *
 * Existing installations with the previous email/password guest account
 * are still supported through signInWithPassword().
 */
export async function ensureGuestSession(): Promise<GuestSession> {
  if (typeof window === "undefined") {
    throw new Error("Guest authentication can only run in the browser.");
  }

  const {
    data: { session },
    error: sessionError
  } = await supabase.auth.getSession();

  if (sessionError) {
    throw new Error(
      `Could not read authentication session: ${sessionError.message}`
    );
  }

  let guestCode = window.localStorage.getItem(GUEST_CODE_STORAGE_KEY);
  let user: User;
  let createdNewAccount = false;
  let recoveryLinked = false;

  // A valid existing Supabase session is reused.
  if (session?.user) {
    user = session.user;

    if (!guestCode) {
      throw new Error(
        "The MediPass recovery UUID is missing. This account cannot be safely matched to a recovery code. Restore it using your saved UUID."
      );
    }

    guestCode = normalizeGuestCode(guestCode);

    if (!isValidGuestCode(guestCode)) {
      throw new Error("The saved MediPass recovery UUID is invalid.");
    }

    // Older sessions may still be anonymous because identity linking
    // could not complete on the first visit. Retry it on the next load.
    if (user.is_anonymous) {
      try {
        user = await linkAnonymousAccount(guestCode);
        recoveryLinked = true;
      } catch (linkError) {
        console.warn(
          "MediPass account is active, but recovery UUID linking is pending:",
          linkError
        );
        recoveryLinked = false;
      }
    } else {
      recoveryLinked = true;
    }

    await createOrUpdateProfile(user.id);

    return {
      user,
      guestCode,
      createdNewAccount: false,
      recoveryLinked
    };
  }

  // If a UUID exists, first try to restore an existing linked account.
  if (guestCode) {
    guestCode = normalizeGuestCode(guestCode);

    if (!isValidGuestCode(guestCode)) {
      throw new Error("The saved MediPass recovery UUID is invalid.");
    }

    const { data, error } = await supabase.auth.signInWithPassword({
      email: createSyntheticEmail(guestCode),
      password: guestCode
    });

    if (!error && data.user && data.session) {
      user = data.user;
      recoveryLinked = true;
    } else {
      // This fallback handles an earlier failed sign-up attempt where
      // the browser saved the UUID but Supabase never created the account.
      const { data: anonymousData, error: anonymousError } =
        await supabase.auth.signInAnonymously({
          options: {
            data: {
              account_type: "medipass_guest"
            }
          }
        });

      if (anonymousError || !anonymousData.user || !anonymousData.session) {
        throw new Error(
          `Could not start a guest session. Enable Anonymous Sign-Ins in Supabase Authentication settings. ${anonymousError?.message ?? error?.message ?? ""}`
        );
      }

      user = anonymousData.user;
      createdNewAccount = true;

      try {
        user = await linkAnonymousAccount(guestCode);
        recoveryLinked = true;
      } catch (linkError) {
        // Keep the current guest session usable. The recovery code is
        // shown as pending in the UI until the identity link succeeds.
        console.warn(
          "MediPass account is active, but recovery UUID linking is pending:",
          linkError
        );
        recoveryLinked = false;
      }
    }
  } else {
    // New installation: anonymous sign-in avoids email sign-up rate limits.
    guestCode = crypto.randomUUID().toLowerCase();

    window.localStorage.setItem(GUEST_CODE_STORAGE_KEY, guestCode);

    const { data, error } = await supabase.auth.signInAnonymously({
      options: {
        data: {
          account_type: "medipass_guest"
        }
      }
    });

    if (error || !data.user || !data.session) {
      // Keep the UUID so a transient error does not generate a new one
      // on every refresh. The UI will show the actual error to the user.
      throw new Error(
        `Could not create your guest session: ${error?.message ?? "No authenticated session was returned."} Enable Anonymous Sign-Ins in Supabase Authentication settings.`
      );
    }

    user = data.user;
    createdNewAccount = true;

    try {
      user = await linkAnonymousAccount(guestCode);
      recoveryLinked = true;
    } catch (linkError) {
      // The anonymous session itself remains usable even if linking fails.
      // The home screen clearly warns that cross-device recovery is pending.
      console.warn(
        "MediPass account is active, but recovery UUID linking is pending:",
        linkError
      );
      recoveryLinked = false;
    }
  }

  await createOrUpdateProfile(user.id);

  return {
    user,
    guestCode,
    createdNewAccount,
    recoveryLinked
  };
}

/**
 * Restore a previously linked guest account on another device.
 * The UUID is both the deterministic synthetic email password and
 * the value stored locally for future visits.
 */
export async function restoreGuestSession(
  inputCode: string
): Promise<GuestSession> {
  if (typeof window === "undefined") {
    throw new Error("Account restoration can only run in the browser.");
  }

  const guestCode = normalizeGuestCode(inputCode);

  if (!isValidGuestCode(guestCode)) {
    throw new Error("Please enter a valid MediPass UUID.");
  }

  await supabase.auth.signOut();

  const { data, error } = await supabase.auth.signInWithPassword({
    email: createSyntheticEmail(guestCode),
    password: guestCode
  });

  if (error || !data.user || !data.session) {
    throw new Error(
      "The recovery UUID could not sign in. Confirm that account linking completed on the original device and check that the UUID is correct."
    );
  }

  window.localStorage.setItem(GUEST_CODE_STORAGE_KEY, guestCode);

  await createOrUpdateProfile(data.user.id);

  return {
    user: data.user,
    guestCode,
    createdNewAccount: false,
    recoveryLinked: true
  };
}

export function getGuestCode(): string | null {
  if (typeof window === "undefined") {
    return null;
  }

  return window.localStorage.getItem(GUEST_CODE_STORAGE_KEY);
}
