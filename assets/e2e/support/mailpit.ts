import {expect, type APIRequestContext} from "@playwright/test";

interface MailpitAddress {
  Address: string;
}

interface MailpitSummary {
  ID: string;
  Subject: string;
  To: MailpitAddress[];
}

interface MailpitIndex {
  messages: MailpitSummary[];
}

interface MailpitMessage {
  Text: string;
}

const mailpitURL =
  process.env.MAILPIT_URL ??
  `http://${process.env.MAILER_HOST ?? "127.0.0.1"}:${
    process.env.MAILPIT_HTTP_PORT ?? "8025"
  }`;

export async function waitForMagicLink(
  request: APIRequestContext,
  email: string,
): Promise<string> {
  let messageID: string | null = null;

  await expect
    .poll(
      async () => {
        const response = await request.get(`${mailpitURL}/api/v1/messages`);
        if (!response.ok()) return null;

        const index = (await response.json()) as MailpitIndex;
        const message = index.messages.find(
          candidate =>
            candidate.Subject === "Confirmation instructions" &&
            candidate.To.some(recipient => recipient.Address === email),
        );

        messageID = message?.ID ?? null;
        return messageID;
      },
      {
        message: `wait for the confirmation email sent to ${email}`,
        timeout: 20_000,
        intervals: [200, 400, 800, 1_000],
      },
    )
    .not.toBeNull();

  if (!messageID) {
    throw new Error(`Mailpit did not return a confirmation email for ${email}`);
  }

  const response = await request.get(
    `${mailpitURL}/api/v1/message/${messageID}`,
  );
  expect(response.ok()).toBe(true);

  const message = (await response.json()) as MailpitMessage;
  const link = message.Text.match(
    /https?:\/\/[^\s]+\/users\/log-in\/[A-Za-z0-9_-]+/,
  )?.[0];

  if (!link) {
    throw new Error(`Confirmation email for ${email} had no magic link`);
  }

  const url = new URL(link);
  return `${url.pathname}${url.search}`;
}
