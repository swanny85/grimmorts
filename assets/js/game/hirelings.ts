import type {DurableHireling} from "./bootstrap";

export function selectableHirelings(
  hirelings: readonly DurableHireling[],
): DurableHireling[] {
  return hirelings.filter(
    hireling =>
      hireling.status === "active" || hireling.status === "grace",
  );
}

export function resolveSelectedHireling(
  hirelings: readonly DurableHireling[],
  selectedID: string | null,
): DurableHireling | null {
  const selectable = selectableHirelings(hirelings);

  return (
    selectable.find(hireling => hireling.id === selectedID) ??
    selectable[0] ??
    null
  );
}
