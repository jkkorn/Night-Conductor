import { Icon, MenuBarExtra } from "@raycast/api";
import { useEffect, useState } from "react";
import { fetchUsage, Usage } from "./lib/usage";

export default function Command() {
  const [usage, setUsage] = useState<Usage>();
  const [error, setError] = useState<string>();
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    fetchUsage()
      .then(setUsage)
      .catch((e) => setError(e instanceof Error ? e.message : String(e)))
      .finally(() => setLoading(false));
  }, []);

  const title =
    usage?.fiveHour !== null && usage?.fiveHour !== undefined
      ? `${Math.round(usage.fiveHour)}%`
      : undefined;

  return (
    <MenuBarExtra
      icon={Icon.Moon}
      title={title}
      isLoading={loading}
      tooltip="Night Conductor"
    >
      <MenuBarExtra.Section title="Claude usage">
        <MenuBarExtra.Item
          title="5-hour window"
          subtitle={
            usage?.fiveHour !== null && usage?.fiveHour !== undefined
              ? `${Math.round(usage.fiveHour)}%`
              : "—"
          }
        />
        <MenuBarExtra.Item
          title="Weekly budget"
          subtitle={usage ? `${Math.round(usage.weekly)}%` : "—"}
        />
      </MenuBarExtra.Section>
      {error && (
        <MenuBarExtra.Section>
          <MenuBarExtra.Item
            title="Couldn't read usage"
            subtitle={error}
            icon={Icon.Warning}
          />
        </MenuBarExtra.Section>
      )}
    </MenuBarExtra>
  );
}
