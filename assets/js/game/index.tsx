import {createRoot, type Root} from "react-dom/client";

import {GameClient} from "./GameClient";

interface GameHookContext {
  el: HTMLElement;
  gameRoot?: Root;
}

export const GameClientHook = {
  mounted(this: GameHookContext) {
    this.gameRoot = createRoot(this.el);
    this.gameRoot.render(
      <GameClient
        playerName={this.el.dataset.playerName ?? "Aldren"}
        token={this.el.dataset.gameToken ?? ""}
        classKey={this.el.dataset.classKey ?? "vanguard"}
        level={Number.parseInt(this.el.dataset.level ?? "1", 10)}
      />,
    );
  },

  destroyed(this: GameHookContext) {
    this.gameRoot?.unmount();
    this.gameRoot = undefined;
  },
};
