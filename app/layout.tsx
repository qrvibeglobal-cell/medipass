import type { Metadata, Viewport } from "next";
import "./globals.css";
import PWARegister from "./pwa-register";

export const metadata: Metadata = {
  title: {
    default: "MediPass",
    template: "%s | MediPass"
  },
  description: "Your personal digital medication passport.",
  applicationName: "MediPass",
  manifest: "/manifest.json",
  icons: {
    icon: "/icons/medipass.svg",
    apple: "/icons/medipass.svg"
  },
  appleWebApp: {
    capable: true,
    statusBarStyle: "default",
    title: "MediPass"
  }
};

export const viewport: Viewport = {
  width: "device-width",
  initialScale: 1,
  themeColor: "#1478D4",
  viewportFit: "cover"
};

export default function RootLayout({
  children
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body>
        <PWARegister />
        <div className="flex min-h-dvh flex-col">
          <main className="flex-1">{children}</main>
          <footer className="border-t border-slate-100 bg-white px-4 py-3 text-center">
            <p className="text-[10px] leading-relaxed text-slate-400">
              Disclaimer: MediPass is a personal medication log tool and does not provide medical advice, diagnosis, or treatment.
            </p>
          </footer>
        </div>
      </body>
    </html>
  );
}
