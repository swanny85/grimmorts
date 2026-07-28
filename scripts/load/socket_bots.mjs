import {readFileSync} from "node:fs";

import {Socket} from "../../assets/node_modules/phoenix/priv/static/phoenix.mjs";

const url =
  process.env.GAME_SOCKET_URL ||
  "wss://web.grimmorts.orb.local/game_socket";
const durationSeconds = positiveInteger(
  process.env.DURATION_SECONDS || "1800",
  "DURATION_SECONDS",
);
const tokens = loadTokens();
const requestedPlayers = positiveInteger(
  process.env.PLAYERS || String(tokens.length),
  "PLAYERS",
);

if (tokens.length < requestedPlayers) {
  throw new Error(
    `Need ${requestedPlayers} distinct character tokens; received ${tokens.length}. ` +
      "One authoritative session is allowed per character.",
  );
}

const clients = [];
let joined = 0;
let rejected = 0;

for (let index = 0; index < requestedPlayers; index += 1) {
  const client = {
    index,
    sequence: 0,
    serverTick: 0,
    joined: false,
    socket: null,
    channel: null,
  };
  const socket = new Socket(url, {
    params: {token: tokens[index], protocol_version: 1},
  });
  const channel = socket.channel("zone:public", () => ({
    protocol_version: 1,
    binary_frames: false,
    last_server_tick: client.serverTick,
  }));

  const captureTick = payload => {
    const frame =
      payload?.snapshot && typeof payload.snapshot === "object"
        ? payload.snapshot
        : payload;
    if (Number.isSafeInteger(frame?.server_tick)) {
      client.serverTick = Math.max(client.serverTick, frame.server_tick);
    }
  };

  channel.on("state_delta", captureTick);
  channel.on("full_snapshot", captureTick);
  socket.connect();

  channel
    .join(5_000)
    .receive("ok", payload => {
      captureTick(payload);
      if (!client.joined) {
        client.joined = true;
        joined += 1;
      }
    })
    .receive("error", error => {
      rejected += 1;
      process.stderr.write(
        `join rejected for bot ${index + 1}: ${JSON.stringify(error)}\n`,
      );
    });

  client.socket = socket;
  client.channel = channel;
  clients.push(client);
}

const commandTimer = setInterval(() => {
  for (const client of clients) {
    if (!client.joined) continue;

    client.sequence += 1;
    client.channel.push("command", {
      protocol_version: 1,
      type: "move_to",
      client_seq: client.sequence,
      server_tick: client.serverTick,
      payload: {
        x:
          ((client.index * 137 + client.sequence * 31) % 30_000) -
          15_000,
        z:
          ((client.index * 71 + client.sequence * 47) % 60_000) -
          30_000,
      },
    });
  }
}, 1_000);

setTimeout(() => {
  clearInterval(commandTimer);

  for (const {channel, socket} of clients) {
    channel.leave();
    socket.disconnect();
  }

  const result = {
    requested: requestedPlayers,
    joined,
    rejected,
    durationSeconds,
  };
  console.log(JSON.stringify(result));
  process.exit(joined === requestedPlayers && rejected === 0 ? 0 : 1);
}, durationSeconds * 1_000);

function loadTokens() {
  const tokenFile = process.env.GAME_SOCKET_TOKENS_FILE;
  const inlineTokens = process.env.GAME_SOCKET_TOKENS;
  let raw;

  if (tokenFile) {
    raw = readFileSync(tokenFile, "utf8");
  } else if (inlineTokens) {
    raw = inlineTokens;
  } else {
    throw new Error(
      "Set GAME_SOCKET_TOKENS_FILE to a JSON array or newline-delimited file " +
        "of distinct, server-issued character tokens.",
    );
  }

  const trimmed = raw.trim();
  if (!trimmed) return [];

  const parsed = trimmed.startsWith("[")
    ? JSON.parse(trimmed)
    : trimmed.split(/\r?\n/);

  if (!Array.isArray(parsed) || !parsed.every(token => typeof token === "string")) {
    throw new Error("The socket token source must contain only strings.");
  }

  return parsed.map(token => token.trim()).filter(Boolean);
}

function positiveInteger(raw, name) {
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value <= 0) {
    throw new Error(`${name} must be a positive integer.`);
  }
  return value;
}
