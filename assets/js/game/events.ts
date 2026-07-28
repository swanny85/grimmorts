export interface AuthoritativeFrameEvent extends Record<string, unknown> {
  server_tick: number;
}

export class FrameEventDeduper {
  private readonly seen = new Set<string>();
  private readonly order: string[] = [];
  private readonly capacity: number;

  constructor(capacity = 512) {
    this.capacity = capacity;
  }

  consume(payload: unknown, fallbackTick: number): AuthoritativeFrameEvent[] {
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) return [];

    const root = payload as Record<string, unknown>;
    const frame =
      root.snapshot && typeof root.snapshot === "object" && !Array.isArray(root.snapshot)
        ? (root.snapshot as Record<string, unknown>)
        : root;
    const events = Array.isArray(frame.events) ? frame.events : [];
    const frameTick =
      typeof frame.server_tick === "number" ? frame.server_tick : fallbackTick;
    const fresh: AuthoritativeFrameEvent[] = [];

    for (const rawEvent of events) {
      if (!rawEvent || typeof rawEvent !== "object" || Array.isArray(rawEvent)) {
        continue;
      }

      const event = rawEvent as Record<string, unknown>;
      const eventTick =
        typeof event.server_tick === "number" ? event.server_tick : frameTick;
      const identity =
        event.event_key ??
        event.kill_id ??
        event.id ??
        stableEventIdentity(event);
      const key = `${eventTick}:${String(identity)}`;

      if (this.seen.has(key)) continue;

      this.seen.add(key);
      this.order.push(key);

      if (this.order.length > this.capacity) {
        const expired = this.order.shift();
        if (expired) this.seen.delete(expired);
      }

      fresh.push({...event, server_tick: eventTick});
    }

    return fresh;
  }
}

function stableEventIdentity(event: Record<string, unknown>): string {
  return JSON.stringify(
    Object.keys(event)
      .sort()
      .reduce<Record<string, unknown>>((sorted, key) => {
        sorted[key] = event[key];
        return sorted;
      }, {}),
  );
}
