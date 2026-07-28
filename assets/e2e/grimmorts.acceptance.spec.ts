import {expect, test} from "@playwright/test";

import {waitForMagicLink} from "./support/mailpit";

test("unauthenticated account and roster boundaries are present", async ({
  page,
}) => {
  await page.goto("/characters");
  await expect(page).toHaveURL(/\/users\/log-in$/);
  await expect(page.locator("#login_form_magic")).toBeVisible();
  await expect(page.locator("#login_form_password")).toBeVisible();

  await page.goto("/users/register");
  await expect(page.locator("#registration_form")).toBeVisible();
  await expect(
    page.locator("#registration_form input[type='email']"),
  ).toBeEditable();
  await expect(
    page.getByRole("button", {name: "Create an account"}),
  ).toBeEnabled();
});

test("registers, confirms, creates a character, and joins authoritative state", async ({
  page,
  request,
}, testInfo) => {
  const suffix = `${Date.now().toString(36)}${testInfo.workerIndex}`;
  const email = `e2e-${testInfo.project.name}-${suffix}@grimmorts.local`;
  const characterName = `E2e${suffix}`.slice(0, 20);

  await page.goto("/users/register");
  await page
    .locator("#registration_form input[type='email']")
    .fill(email);
  await page.getByRole("button", {name: "Create an account"}).click();

  await expect(page).toHaveURL(/\/users\/log-in$/);
  const confirmationPath = await waitForMagicLink(request, email);

  await page.goto(confirmationPath);
  await expect(page.locator("#confirmation_form")).toBeVisible();
  await page.locator("#confirmation_form button").first().click();
  await expect(page).not.toHaveURL(/\/users\/log-in\//);

  await page.goto("/characters");
  await expect(page.locator("#character-roster-page")).toBeVisible();
  await expect(page.locator("#roster-capacity")).toContainText("0/8");

  await page.locator("#character_name").fill(characterName);
  await page.locator("#character_class_key").selectOption("wizard");
  await page.locator("#create-character-button").click();

  const character = page.locator(
    `[data-character-name="${characterName}"]`,
  );
  await expect(character).toBeVisible();
  await expect(page.locator("#roster-capacity")).toContainText("1/8");

  await character.getByRole("button", {name: "Select"}).click();
  await expect(character.getByText("Selected", {exact: true})).toBeVisible();
  const enterRealm = character.getByRole("link", {name: "Enter realm"});
  await expect(enterRealm).toBeVisible();

  const bootstrapResponse = await page.request.get("/api/game/bootstrap");
  expect(bootstrapResponse.ok()).toBe(true);

  const bootstrap = (await bootstrapResponse.json()) as {
    api_version: number;
    character: {name: string};
    session: {protocol_version: number; socket_path: string};
  };

  expect(bootstrap.api_version).toBe(1);
  expect(bootstrap.character.name).toBe(characterName);
  expect(bootstrap.session.protocol_version).toBeGreaterThan(0);
  expect(bootstrap.session.socket_path).toBe("/game_socket");

  await enterRealm.click();
  await expect(page).toHaveURL(/\/game$/);
  await expect(page.locator("#game-live-page")).toBeVisible();
  await expect(page.locator("#grimmorts-game")).toHaveAttribute(
    "data-player-name",
    characterName,
  );
  await expect(page.locator("#grimmorts-world")).toBeVisible();
  await expect(page.locator(".player-name strong")).toHaveText(characterName);
  await expect(page.locator(".connection-state")).toContainText(
    "Realm online",
    {timeout: 30_000},
  );
  await expect(page.locator(".world-loading")).toHaveCount(0);
  await expect(page.getByRole("navigation", {name: "Abilities"})).toBeVisible();
  await expect(page.getByRole("complementary", {name: "Party"})).toBeVisible();

  const minimap = page.getByRole("region", {name: "Briarwatch minimap"});
  await minimap.getByRole("button", {name: "Target Captain Orra"}).click();
  await expect(page.locator(".target-frame")).toContainText("Captain Orra");

  await page
    .getByRole("button", {name: `Target ${characterName}`})
    .click();
  await expect(page.locator(".target-frame")).toContainText(characterName);
  await expect(page.locator(".target-frame")).toContainText("Ally");
  await expect(page.locator(".target-frame")).toContainText("Selected ally");

  await page.getByRole("button", {name: /Inventory/}).click();
  const inventory = page.getByRole("region", {name: "Inventory"});
  await expect(inventory).toBeVisible();
  await expect(inventory).toContainText("Wayfarer's Satchel");
  await expect(inventory.locator(".equipment-slot")).toHaveCount(16);
  await expect(inventory.locator(".bag-selector button")).toHaveCount(4);
  await expect(inventory.locator(".bag-grid .bag-slot")).toHaveCount(8);
  await inventory.getByRole("button", {name: "Close inventory"}).click();

  await page.locator(".action-bar .ability").filter({hasText: "Starfall"}).click();
  await expect(page.locator(".world-hint")).toContainText(
    "Aim Starfall, then click or tap the ground",
  );

  const partyPanel = page.getByRole("complementary", {name: "Party"});
  await partyPanel.locator(".recruiter-trigger").click();

  const recruitMara = partyPanel
    .locator(".recruiter-catalog article")
    .filter({hasText: "Mara Venn"});
  await recruitMara.getByRole("button").click();
  await expect(
    partyPanel.getByRole("button", {
      name: "Select Mara Venn for tactics",
    }),
  ).toBeVisible();

  const recruitCaldus = partyPanel
    .locator(".recruiter-catalog article")
    .filter({hasText: "Brother Caldus"});
  await recruitCaldus.getByRole("button").click();

  const maraTactics = partyPanel.getByRole("button", {
    name: "Select Mara Venn for tactics",
  });
  const caldusTactics = partyPanel.getByRole("button", {
    name: "Select Brother Caldus for tactics",
  });
  await expect(maraTactics).toHaveAttribute("aria-pressed", "true");
  await expect(caldusTactics).toHaveAttribute("aria-pressed", "false");

  await caldusTactics.click();
  await expect(caldusTactics).toHaveAttribute("aria-pressed", "true");
  await expect(maraTactics).toHaveAttribute("aria-pressed", "false");

  const orders = partyPanel.locator(".orders-trigger");
  await expect(orders).toContainText("Brother Caldus");
  await expect(orders).toBeEnabled();
  await orders.click();
  await partyPanel.locator(".orders-menu").getByRole("button", {
    name: "retreat",
  }).click();
  await expect(orders).toContainText("retreat");

  await maraTactics.click();
  await partyPanel.getByRole("button", {
    name: "Dismiss selected hireling Mara Venn",
  }).click();
  await expect(maraTactics).toHaveCount(0);
  await expect(caldusTactics).toHaveAttribute("aria-pressed", "true");
  await expect(orders).toContainText("Brother Caldus");
});
