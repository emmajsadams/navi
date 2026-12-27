import type { ReactNode } from "react";
import { SetupMissing } from "../../components/setup-missing";
import { Shell } from "../../components/shell";
import { setupAvailable } from "../../lib/setup";
/** Shared by every signed-in page, so going from one to another keeps what is already loaded. */
export default function Layout({ children }: { children: ReactNode }) { return setupAvailable() ? <Shell>{children}</Shell> : <SetupMissing />; }
