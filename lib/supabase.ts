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

  if (session?.user) {
    if (!guestCode) {
      throw new Error(
        "The MediPass recovery code is missing. Please restore your account using your saved UUID."
      );
    }

    await createOrUpdateProfile(session.user.id);

    return {
      user: session.user,
      guestCode,
      createdNewAccount: false
    };
  }

  let user: User;
  let createdNewAccount = false;

  if (guestCode) {
    guestCode = normalizeGuestCode(guestCode);

    if (!isValidGuestCode(guestCode)) {
      throw new Error("The saved MediPass recovery code is invalid.");
    }

    const { data, error } = await supabase.auth.signInWithPassword({
      email: createSyntheticEmail(guestCode),
      password: guestCode
    });

    if (error || !data.user) {
      throw new Error(
        "Could not restore your guest account. Please check your connection or restore using your original recovery UUID."
      );
    }

    user = data.user;
  } else {
    guestCode = crypto.randomUUID().toLowerCase();

    window.localStorage.setItem(GUEST_CODE_STORAGE_KEY, guestCode);

    const { data, error } = await supabase.auth.signUp({
      email: createSyntheticEmail(guestCode),
      password: guestCode,
      options: {
        data: {
          account_type: "medipass_guest"
        }
      }
    });

    if (error) {
      window.localStorage.removeItem(GUEST_CODE_STORAGE_KEY);
      throw new Error(
        `Could not create your guest account: ${error.message}`
      );
    }

    if (!data.user || !data.session) {
      throw new Error(
        "Guest account creation did not return an active session. Check that email confirmation is disabled in Supabase."
      );
    }

    user = data.user;
    createdNewAccount = true;
  }

  await createOrUpdateProfile(user.id);

  return {
    user,
    guestCode,
    createdNewAccount
  };
}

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
      "The recovery code was not accepted. Please check the UUID."
    );
  }

  window.localStorage.setItem(GUEST_CODE_STORAGE_KEY, guestCode);

  await createOrUpdateProfile(data.user.id);

  return {
    user: data.user,
    guestCode,
    createdNewAccount: false
  };
}

export function getGuestCode(): string | null {
  if (typeof window === "undefined") {
    return null;
  }

  return window.localStorage.getItem(GUEST_CODE_STORAGE_KEY);
}
