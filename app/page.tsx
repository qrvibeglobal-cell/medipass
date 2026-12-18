"use client";

import { useEffect, useMemo, useState } from "react";
import Link from "next/link";
import {
  Activity,
  AlertTriangle,
  CalendarDays,
  Check,
  CheckCircle2,
  Clock3,
  Copy,
  House,
  LoaderCircle,
  Pill,
  Plus,
  Share2,
  ShieldCheck,
  Store
} from "lucide-react";
import { ensureGuestSession, supabase } from "@/lib/supabase";

type Language = "en" | "tl";

type Medication = {
  id: string;
  name: string;
  dosage: string | null;
  frequency: string | null;
  timing: string[] | null;
  provider: string | null;
  started_at: string;
  ingredient_key: string | null;
  last_taken_at: string | null;
};

type Dictionary = {
  title: string;
  subtitle: string;
  activeMedications: string;
  medicationCount: string;
  allergyWarning: string;
  allergyDescription: string;
  duplicateWarning: string;
  duplicateDescription: string;
  noMedications: string;
  noMedicationsDescription: string;
  addFirstMedication: string;
  schedule: string;
  provider: string;
  started: string;
  notSpecified: string;
  takenToday: string;
  markTaken: string;
  guestAccount: string;
  recoveryCode: string;
  copyCode: string;
  copied: string;
  recoveryWarning: string;
  recoveryLinked: string;
  recoveryPending: string;
  home: string;
  add: string;
  share: string;
  pharmacy: string;
  loading: string;
  loadingError: string;
  reload: string;
  morning: string;
  afternoon: string;
  evening: string;
  bedtime: string;
  asNeeded: string;
  medicineSafety: string;
};

const translations: Record<Language, Dictionary> = {
  en: {
    title: "Your medication record",
    subtitle: "Your medicines, organized in one place.",
    activeMedications: "Active medications",
    medicationCount: "registered medications",
    allergyWarning: "Allergy information recorded",
    allergyDescription:
      "Your allergy information is saved. Ingredient-level allergy matching is not enabled. Please confirm your medicines with a pharmacist.",
    duplicateWarning: "Possible duplicate medication",
    duplicateDescription:
      "Some records have the same ingredient key or exact medicine name. Please ask a pharmacist to check them.",
    noMedications: "No medications yet",
    noMedicationsDescription:
      "Add your first medication to start building your digital medication record.",
    addFirstMedication: "Add medication",
    schedule: "Schedule",
    provider: "Prescribed by",
    started: "Started",
    notSpecified: "Not specified",
    takenToday: "Taken today",
    markTaken: "I took this today",
    guestAccount: "Guest account",
    recoveryCode: "Your recovery UUID",
    copyCode: "Copy recovery code",
    copied: "Copied",
    recoveryWarning:
      "Keep this UUID private. Anyone who obtains it can access your medication account.",
    recoveryLinked: "Recovery is ready. You can use this UUID to restore your account on another device.",
    recoveryPending: "Your account is working, but UUID recovery is not linked yet. Keep this device and UUID safe, and check your Supabase Email confirmation setting.",
    home: "Home",
    add: "Add",
    share: "Show doctor",
    pharmacy: "Pharmacy",
    loading: "Loading your medication record...",
    loadingError: "Unable to load MediPass.",
    reload: "Try again",
    morning: "Morning",
    afternoon: "Afternoon",
    evening: "Evening",
    bedtime: "Bedtime",
    asNeeded: "As needed",
    medicineSafety: "Medication safety"
  },
  tl: {
    title: "Iyong tala ng gamot",
    subtitle: "Nasa iisang lugar ang iyong mga gamot.",
    activeMedications: "Mga kasalukuyang gamot",
    medicationCount: "rehistradong gamot",
    allergyWarning: "May naka-save na impormasyon tungkol sa allergy",
    allergyDescription:
      "Naka-save ang impormasyon tungkol sa iyong allergy. Hindi pa aktibo ang awtomatikong pagtutugma ng mga sangkap. Kumonsulta sa parmasyutiko.",
    duplicateWarning: "Posibleng magkaparehong gamot",
    duplicateDescription:
      "May mga tala na magkapareho ang ingredient key o pangalan. Ipasuri ito sa parmasyutiko.",
    noMedications: "Wala pang nakarehistrong gamot",
    noMedicationsDescription:
      "Magdagdag ng iyong unang gamot upang simulan ang iyong digital medication record.",
    addFirstMedication: "Magdagdag ng gamot",
    schedule: "Oras ng pag-inom",
    provider: "Nagreseta",
    started: "Sinimulan",
    notSpecified: "Hindi tinukoy",
    takenToday: "Nainom na ngayong araw",
    markTaken: "Nainom ko na ito ngayon",
    guestAccount: "Guest account",
    recoveryCode: "Iyong recovery UUID",
    copyCode: "Kopyahin ang recovery code",
    copied: "Nakopya na",
    recoveryWarning:
      "Panatilihing pribado ang UUID na ito. Maaaring ma-access ng ibang tao ang iyong account kapag nakuha nila ito.",
    recoveryLinked: "Handa na ang recovery. Maaari mong gamitin ang UUID na ito upang ibalik ang account sa ibang device.",
    recoveryPending: "Gumagana ang iyong account, ngunit hindi pa nakakabit ang UUID recovery. Itago nang ligtas ang device at UUID, at tingnan ang Email confirmation setting sa Supabase.",
    home: "Home",
    add: "Idagdag",
    share: "Ipakita sa doktor",
    pharmacy: "Botika",
    loading: "Kinukuha ang iyong tala ng gamot...",
    loadingError: "Hindi ma-load ang MediPass.",
    reload: "Subukan muli",
    morning: "Umaga",
    afternoon: "Tanghali",
    evening: "Gabi",
    bedtime: "Bago matulog",
    asNeeded: "Kung kinakailangan",
    medicineSafety: "Kaligtasan sa gamot"
  }
};

function isTakenToday(lastTakenAt: string | null): boolean {
  if (!lastTakenAt) return false;

  const lastTaken = new Date(lastTakenAt);
  if (Number.isNaN(lastTaken.getTime())) return false;

  const today = new Date();
  return (
    lastTaken.getFullYear() === today.getFullYear() &&
    lastTaken.getMonth() === today.getMonth() &&
    lastTaken.getDate() === today.getDate()
  );
}

function formatDate(date: string, language: Language): string {
  const parsedDate = new Date(`${date}T12:00:00`);
  if (Number.isNaN(parsedDate.getTime())) return date;

  return new Intl.DateTimeFormat(language === "en" ? "en-US" : "tl-PH", {
    year: "numeric",
    month: "short",
    day: "numeric"
  }).format(parsedDate);
}

function translateTiming(
  timing: string[] | null,
  dictionary: Dictionary
): string {
  if (!timing || timing.length === 0) return dictionary.notSpecified;

  const timingDictionary: Record<string, string> = {
    morning: dictionary.morning,
    afternoon: dictionary.afternoon,
    evening: dictionary.evening,
    bedtime: dictionary.bedtime,
    as_needed: dictionary.asNeeded
  };

  return timing.map((item) => timingDictionary[item] ?? item).join(" · ");
}

export default function HomePage() {
  const [language, setLanguage] = useState<Language>("en");
  const [userId, setUserId] = useState<string | null>(null);
  const [guestCode, setGuestCode] = useState("");
  const [recoveryLinked, setRecoveryLinked] = useState(false);
  const [medications, setMedications] = useState<Medication[]>([]);
  const [allergies, setAllergies] = useState<string[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [busyMedication, setBusyMedication] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);

  const t = translations[language];

  useEffect(() => {
    let mounted = true;

    async function initialize() {
      try {
        setLoading(true);
        setError(null);

        const guest = await ensureGuestSession();
        if (!mounted) return;

        setUserId(guest.user.id);
        setGuestCode(guest.guestCode);
        setRecoveryLinked(guest.recoveryLinked);

        const [medicationResult, profileResult] = await Promise.all([
          supabase
            .from("medications")
            .select(
              "id, name, dosage, frequency, timing, provider, started_at, ingredient_key, last_taken_at"
            )
            .eq("user_id", guest.user.id)
            .eq("is_active", true)
            .order("started_at", { ascending: false }),
          supabase
            .from("users")
            .select("allergies, language")
            .eq("id", guest.user.id)
            .maybeSingle()
        ]);

        if (medicationResult.error) {
          throw new Error(medicationResult.error.message);
        }
        if (profileResult.error) {
          throw new Error(profileResult.error.message);
        }
        if (!mounted) return;

        setMedications((medicationResult.data ?? []) as Medication[]);

        const profile = profileResult.data;
        if (profile) {
          setAllergies(
            Array.isArray(profile.allergies) ? profile.allergies : []
          );
          setLanguage(profile.language === "tl" ? "tl" : "en");
        }
      } catch (err) {
        if (mounted) {
          setError(
            err instanceof Error ? err.message : "An unexpected error occurred."
          );
        }
      } finally {
        if (mounted) setLoading(false);
      }
    }

    void initialize();
    return () => {
      mounted = false;
    };
  }, []);

  const duplicateGroups = useMemo(() => {
    const groups = new Map<string, string[]>();

    for (const medication of medications) {
      const key = (
        medication.ingredient_key?.trim() || medication.name.trim()
      ).toLowerCase();
      if (!key) continue;

      const existing = groups.get(key) ?? [];
      existing.push(medication.name);
      groups.set(key, existing);
    }

    return Array.from(groups.entries())
      .filter(([, names]) => names.length > 1)
      .map(([, names]) => names);
  }, [medications]);

  async function changeLanguage(nextLanguage: Language) {
    const previousLanguage = language;
    setLanguage(nextLanguage);
    if (!userId) return;

    const { error: updateError } = await supabase
      .from("users")
      .update({
        language: nextLanguage,
        updated_at: new Date().toISOString()
      })
      .eq("id", userId);

    if (updateError) {
      setLanguage(previousLanguage);
      setError(`Could not save language preference: ${updateError.message}`);
    }
  }

  async function markMedicationTaken(medication: Medication) {
    if (!userId || busyMedication) return;
    if (isTakenToday(medication.last_taken_at)) return;

    setBusyMedication(medication.id);
    setError(null);
    const now = new Date().toISOString();

    try {
      const { error: updateError } = await supabase
        .from("medications")
        .update({ last_taken_at: now })
        .eq("id", medication.id)
        .eq("user_id", userId);

      if (updateError) throw new Error(updateError.message);

      setMedications((previous) =>
        previous.map((item) =>
          item.id === medication.id
            ? { ...item, last_taken_at: now }
            : item
        )
      );
    } catch (err) {
      setError(
        err instanceof Error ? err.message : "Could not record medication."
      );
    } finally {
      setBusyMedication(null);
    }
  }

  async function copyRecoveryCode() {
    if (!guestCode) return;

    try {
      await navigator.clipboard.writeText(guestCode);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 2000);
    } catch {
      setError(
        "Could not copy the recovery UUID. Please select and copy it manually."
      );
    }
  }

  if (loading) {
    return (
      <div className="flex min-h-[75vh] items-center justify-center px-6">
        <div className="text-center">
          <div className="mx-auto flex h-16 w-16 items-center justify-center rounded-2xl bg-blue-600 text-white shadow-lg shadow-blue-200">
            <Pill size={30} />
          </div>
          <div className="mt-6 flex items-center justify-center gap-2 text-sm font-medium text-slate-600">
            <LoaderCircle size={16} className="animate-spin" />
            {t.loading}
          </div>
        </div>
      </div>
    );
  }

  if (error && !userId) {
    return (
      <div className="flex min-h-[75vh] items-center justify-center px-5">
        <div className="w-full max-w-sm rounded-3xl border border-red-100 bg-white p-7 text-center shadow-sm">
          <div className="mx-auto flex h-14 w-14 items-center justify-center rounded-full bg-red-50 text-red-500">
            <AlertTriangle size={27} />
          </div>
          <h1 className="mt-5 text-xl font-bold text-slate-800">
            {t.loadingError}
          </h1>
          <p className="mt-3 break-words text-sm leading-6 text-slate-500">
            {error}
          </p>
          <button
            onClick={() => window.location.reload()}
            className="mt-6 w-full rounded-xl bg-blue-600 px-5 py-3 font-semibold text-white transition hover:bg-blue-700"
          >
            {t.reload}
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="mx-auto min-h-screen max-w-xl px-4 pb-32 pt-5">
      <header className="mb-6 flex items-center justify-between">
        <div className="flex items-center gap-3">
          <div className="flex h-12 w-12 items-center justify-center rounded-2xl bg-blue-600 text-white shadow-md shadow-blue-200">
            <Pill size={25} />
          </div>
          <div>
            <h1 className="text-xl font-extrabold tracking-tight text-slate-900">
              MediPass
            </h1>
            <p className="text-xs text-slate-500">
              Digital Medication Passport
            </p>
          </div>
        </div>

        <div className="flex rounded-full border border-slate-200 bg-white p-1 shadow-sm">
          <button
            onClick={() => void changeLanguage("en")}
            className={`rounded-full px-3 py-1.5 text-xs font-bold transition ${
              language === "en" ? "bg-blue-600 text-white" : "text-slate-500"
            }`}
            aria-label="English"
          >
            EN
          </button>
          <button
            onClick={() => void changeLanguage("tl")}
            className={`rounded-full px-3 py-1.5 text-xs font-bold transition ${
              language === "tl" ? "bg-blue-600 text-white" : "text-slate-500"
            }`}
            aria-label="Tagalog"
          >
            TL
          </button>
        </div>
      </header>

      <section className="relative mb-6 overflow-hidden rounded-3xl bg-gradient-to-br from-blue-600 to-blue-700 p-6 text-white shadow-lg shadow-blue-200">
        <div className="absolute -right-10 -top-10 h-40 w-40 rounded-full bg-white/10" />
        <div className="absolute -bottom-16 right-20 h-40 w-40 rounded-full bg-white/10" />
        <div className="relative">
          <div className="mb-3 flex items-center gap-2 text-blue-100">
            <ShieldCheck size={16} />
            <span className="text-xs font-semibold tracking-wide">
              {t.guestAccount}
            </span>
          </div>
          <h2 className="text-2xl font-bold leading-tight">{t.title}</h2>
          <p className="mt-2 max-w-xs text-sm leading-relaxed text-blue-100">
            {t.subtitle}
          </p>
          <div className="mt-6 flex items-end justify-between">
            <div>
              <p className="text-xs text-blue-100">{t.activeMedications}</p>
              <p className="mt-1 text-4xl font-extrabold tabular-nums">
                {medications.length}
              </p>
              <p className="mt-1 text-xs text-blue-100">
                {t.medicationCount}
              </p>
            </div>
            <div className="flex h-16 w-16 items-center justify-center rounded-2xl bg-white/15">
              <Activity size={35} />
            </div>
          </div>
        </div>
      </section>

      {error && (
        <div
          role="alert"
          className="mb-5 flex items-start gap-3 rounded-2xl border border-red-200 bg-red-50 p-4 text-sm text-red-700"
        >
          <AlertTriangle size={18} className="mt-0.5 shrink-0" />
          <span className="break-words">{error}</span>
          <button
            onClick={() => setError(null)}
            className="ml-auto font-bold"
            aria-label="Dismiss error"
          >
            ×
          </button>
        </div>
      )}

      {allergies.length > 0 && (
        <section className="mb-4 rounded-2xl border border-amber-300 bg-amber-50 p-4">
          <div className="flex items-start gap-3">
            <div className="mt-0.5 flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-amber-100 text-amber-700">
              <AlertTriangle size={19} />
            </div>
            <div className="min-w-0">
              <h3 className="font-bold text-amber-900">{t.allergyWarning}</h3>
              <p className="mt-1 text-xs leading-relaxed text-amber-800">
                {t.allergyDescription}
              </p>
              <div className="mt-3 flex flex-wrap gap-2">
                {allergies.map((allergy, index) => (
                  <span
                    key={`${allergy}-${index}`}
                    className="rounded-full border border-amber-200 bg-white px-3 py-1 text-xs font-semibold text-amber-800"
                  >
                    {allergy}
                  </span>
                ))}
              </div>
            </div>
          </div>
        </section>
      )}

      {duplicateGroups.length > 0 && (
        <section className="mb-4 rounded-2xl border border-red-300 bg-red-50 p-4">
          <div className="flex items-start gap-3">
            <div className="mt-0.5 flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-red-100 text-red-700">
              <AlertTriangle size={19} />
            </div>
            <div className="min-w-0">
              <h3 className="font-bold text-red-900">{t.duplicateWarning}</h3>
              <p className="mt-1 text-xs leading-relaxed text-red-800">
                {t.duplicateDescription}
              </p>
              <div className="mt-3 space-y-2">
                {duplicateGroups.map((group, index) => (
                  <div
                    key={index}
                    className="rounded-xl bg-white p-3 text-xs font-semibold text-red-800"
                  >
                    {group.join(" / ")}
                  </div>
                ))}
              </div>
            </div>
          </div>
        </section>
      )}

      <section className="mb-6 flex items-start gap-3 rounded-2xl border border-blue-100 bg-blue-50 p-4">
        <ShieldCheck size={19} className="mt-0.5 shrink-0 text-blue-600" />
        <div>
          <h3 className="text-sm font-bold text-blue-900">
            {t.medicineSafety}
          </h3>
          <p className="mt-1 text-xs leading-relaxed text-blue-800">
            MediPass checks for exact duplicate names and ingredient keys only. It does not currently detect drug interactions or medically validate allergy risks.
          </p>
        </div>
      </section>

      <div className="mb-4 flex items-center justify-between">
        <div>
          <h2 className="text-lg font-bold text-slate-900">
            {t.activeMedications}
          </h2>
          <p className="mt-1 text-xs text-slate-500">
            {medications.length} {t.medicationCount}
          </p>
        </div>
        <Link
          href="/add"
          className="flex items-center gap-1 rounded-xl bg-blue-600 px-4 py-2.5 text-xs font-bold text-white shadow-md shadow-blue-100 transition hover:bg-blue-700"
        >
          <Plus size={16} />
          {t.add}
        </Link>
      </div>

      {medications.length === 0 && (
        <section className="rounded-3xl border border-dashed border-slate-300 bg-white px-6 py-10 text-center">
          <div className="mx-auto flex h-16 w-16 items-center justify-center rounded-2xl bg-blue-50 text-blue-600">
            <Pill size={31} />
          </div>
          <h3 className="mt-5 text-lg font-bold text-slate-800">
            {t.noMedications}
          </h3>
          <p className="mx-auto mt-2 max-w-xs text-sm leading-relaxed text-slate-500">
            {t.noMedicationsDescription}
          </p>
          <Link
            href="/add"
            className="mt-6 inline-flex items-center gap-2 rounded-xl bg-blue-600 px-5 py-3 text-sm font-bold text-white shadow-md shadow-blue-100 transition hover:bg-blue-700"
          >
            <Plus size={17} />
            {t.addFirstMedication}
          </Link>
        </section>
      )}

      <div className="space-y-4">
        {medications.map((medication) => {
          const taken = isTakenToday(medication.last_taken_at);
          const busy = busyMedication === medication.id;

          return (
            <article
              key={medication.id}
              className="overflow-hidden rounded-2xl border border-slate-100 bg-white shadow-sm"
            >
              <div className="p-5">
                <div className="flex items-start justify-between gap-3">
                  <div className="flex min-w-0 items-start gap-3">
                    <div className="flex h-12 w-12 shrink-0 items-center justify-center rounded-xl bg-blue-50 text-blue-600">
                      <Pill size={24} />
                    </div>
                    <div className="min-w-0">
                      <h3 className="break-words text-base font-bold text-slate-900">
                        {medication.name}
                      </h3>
                      <p className="mt-1 text-xs font-medium text-slate-500">
                        {medication.dosage || t.notSpecified}
                      </p>
                    </div>
                  </div>
                  {taken && (
                    <span className="flex shrink-0 items-center gap-1 rounded-full bg-emerald-50 px-2.5 py-1 text-[10px] font-bold text-emerald-700">
                      <CheckCircle2 size={12} />
                      {t.takenToday}
                    </span>
                  )}
                </div>

                <div className="mt-5 grid grid-cols-2 gap-3">
                  <div className="rounded-xl bg-slate-50 p-3">
                    <div className="flex items-center gap-1.5 text-[10px] font-bold uppercase tracking-wide text-slate-400">
                      <Clock3 size={12} />
                      {t.schedule}
                    </div>
                    <p className="mt-2 text-xs font-semibold leading-relaxed text-slate-700">
                      {translateTiming(medication.timing, t)}
                    </p>
                    {medication.frequency && (
                      <p className="mt-1 text-[10px] text-slate-500">
                        {medication.frequency}
                      </p>
                    )}
                  </div>
                  <div className="rounded-xl bg-slate-50 p-3">
                    <div className="flex items-center gap-1.5 text-[10px] font-bold uppercase tracking-wide text-slate-400">
                      <CalendarDays size={12} />
                      {t.started}
                    </div>
                    <p className="mt-2 text-xs font-semibold text-slate-700">
                      {formatDate(medication.started_at, language)}
                    </p>
                  </div>
                </div>

                <div className="mt-3 flex items-start gap-2">
                  <Store size={14} className="mt-0.5 shrink-0 text-slate-400" />
                  <div>
                    <p className="text-[10px] font-bold uppercase tracking-wide text-slate-400">
                      {t.provider}
                    </p>
                    <p className="mt-1 text-xs text-slate-600">
                      {medication.provider || t.notSpecified}
                    </p>
                  </div>
                </div>
              </div>

              <div className="border-t border-slate-100 p-3">
                <button
                  onClick={() => void markMedicationTaken(medication)}
                  disabled={taken || busy || busyMedication !== null}
                  className={`flex w-full items-center justify-center gap-2 rounded-xl py-3 text-sm font-bold transition ${
                    taken
                      ? "cursor-default bg-emerald-50 text-emerald-700"
                      : "bg-blue-600 text-white hover:bg-blue-700 disabled:opacity-60"
                  }`}
                >
                  {busy ? (
                    <LoaderCircle size={17} className="animate-spin" />
                  ) : taken ? (
                    <CheckCircle2 size={17} />
                  ) : (
                    <Check size={17} />
                  )}
                  {taken ? t.takenToday : t.markTaken}
                </button>
              </div>
            </article>
          );
        })}
      </div>

      <section className="mt-7 rounded-2xl border border-slate-200 bg-white p-5">
        <div className="flex items-center gap-2">
          <ShieldCheck size={19} className="text-blue-600" />
          <h3 className="text-sm font-bold text-slate-800">
            {t.recoveryCode}
          </h3>
        </div>
        <p className="mt-2 text-xs leading-relaxed text-slate-500">
          {t.recoveryWarning}
        </p>
        <p className={`mt-3 rounded-xl px-3 py-2 text-xs leading-relaxed ${recoveryLinked ? "bg-emerald-50 text-emerald-700" : "bg-amber-50 text-amber-800"}`}>
          {recoveryLinked ? t.recoveryLinked : t.recoveryPending}
        </p>
        <div className="mt-4 flex items-center gap-2">
          <code className="min-w-0 flex-1 break-all rounded-xl bg-slate-50 p-3 text-xs font-semibold text-slate-700">
            {guestCode || "Not available"}
          </code>
          <button
            onClick={() => void copyRecoveryCode()}
            disabled={!guestCode}
            className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-blue-600 text-white transition hover:bg-blue-700 disabled:opacity-50"
            aria-label={t.copyCode}
            title={t.copyCode}
          >
            {copied ? <Check size={18} /> : <Copy size={18} />}
          </button>
        </div>
        {copied && (
          <p className="mt-2 text-xs font-semibold text-emerald-600">
            {t.copied}
          </p>
        )}
      </section>

      <nav
        className="fixed bottom-0 left-0 right-0 z-40 border-t border-slate-200 bg-white/95 shadow-[0_-6px_20px_rgba(15,45,80,0.05)] backdrop-blur-md"
        style={{ paddingBottom: "max(10px, env(safe-area-inset-bottom))" }}
      >
        <div className="mx-auto flex max-w-xl items-center justify-around px-2 pt-3">
          <Link
            href="/"
            className="flex min-w-0 flex-1 flex-col items-center gap-1 text-blue-600"
          >
            <House size={21} />
            <span className="text-[10px] font-bold">{t.home}</span>
          </Link>
          <Link
            href="/add"
            className="flex min-w-0 flex-1 flex-col items-center gap-1 text-slate-400 transition hover:text-blue-600"
          >
            <Plus size={21} />
            <span className="text-[10px] font-semibold">{t.add}</span>
          </Link>
          <Link
            href="/share"
            className="flex min-w-0 flex-1 flex-col items-center gap-1 text-slate-400 transition hover:text-blue-600"
          >
            <Share2 size={21} />
            <span className="text-[10px] font-semibold">{t.share}</span>
          </Link>
          <Link
            href="/pharmacy"
            className="flex min-w-0 flex-1 flex-col items-center gap-1 text-slate-400 transition hover:text-blue-600"
          >
            <Store size={21} />
            <span className="text-[10px] font-semibold">{t.pharmacy}</span>
          </Link>
        </div>
      </nav>
    </div>
  );
}
