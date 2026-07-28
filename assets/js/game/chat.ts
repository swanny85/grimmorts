const PARTY_ID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function normalizePartyId(value: string | null): string | null {
  return value && PARTY_ID_PATTERN.test(value) ? value.toLowerCase() : null;
}

export function partyChatTopic(value: string | null): string | null {
  const partyId = normalizePartyId(value);
  return partyId ? `chat:group:${partyId}` : null;
}
