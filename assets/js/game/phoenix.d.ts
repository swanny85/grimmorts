declare module "phoenix" {
  export class Push {
    receive(status: string, callback: (response: unknown) => void): Push;
  }

  export class Channel {
    join(timeout?: number): Push;
    push(event: string, payload: unknown, timeout?: number): Push;
    on(event: string, callback: (payload: unknown) => void): number;
    leave(timeout?: number): Push;
  }

  export class Socket {
    constructor(endpoint: string, options?: Record<string, unknown>);
    connect(params?: Record<string, unknown>): void;
    disconnect(callback?: () => void, code?: number, reason?: string): void;
    channel(topic: string, params?: Record<string, unknown>): Channel;
    onError(callback: (error?: unknown) => void): void;
    onClose(callback: (event?: unknown) => void): void;
  }
}
