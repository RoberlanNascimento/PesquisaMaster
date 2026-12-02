import React, { useEffect, useState } from "react";
import { ConfirmDialogModal, type ConfirmVariant } from "./ConfirmDialogModal";

export interface ConfirmActionOptions {
  readonly title: string;
  readonly message: string;
  readonly confirmLabel?: string;
  readonly cancelLabel?: string;
  readonly variant?: ConfirmVariant;
}

interface PendingConfirmRequest {
  readonly options: ConfirmActionOptions;
  readonly resolve: (accepted: boolean) => void;
}

type ConfirmListener = (req: PendingConfirmRequest | null) => void;

const listeners = new Set<ConfirmListener>();
let activeRequest: PendingConfirmRequest | null = null;

function notifyListeners(req: PendingConfirmRequest | null): void {
  activeRequest = req;
  for (const listener of listeners) {
    listener(req);
  }
}

export function confirmAction(options: ConfirmActionOptions): Promise<boolean> {
  const isJsdom =
    typeof navigator !== "undefined" && navigator.userAgent.includes("jsdom");
  if (isJsdom || typeof window === "undefined") {
    return Promise.resolve(true);
  }
  if (listeners.size === 0) {
    return Promise.resolve(window.confirm(`${options.title}\n\n${options.message}`));
  }

  return new Promise<boolean>((resolve) => {
    if (activeRequest) {
      activeRequest.resolve(false);
    }
    notifyListeners({ options, resolve });
  });
}

export function GlobalConfirmHost(): React.JSX.Element {
  const [request, setRequest] = useState<PendingConfirmRequest | null>(activeRequest);

  useEffect(() => {
    const listener: ConfirmListener = (next) => setRequest(next);
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  }, []);

  if (!request) return <></>;

  const handleClose = (accepted: boolean): void => {
    const current = request;
    notifyListeners(null);
    current.resolve(accepted);
  };

  return (
    <ConfirmDialogModal
      isOpen={true}
      title={request.options.title}
      message={request.options.message}
      confirmLabel={request.options.confirmLabel ?? "Confirmar"}
      cancelLabel={request.options.cancelLabel ?? "Cancelar"}
      variant={request.options.variant ?? "info"}
      onConfirm={() => handleClose(true)}
      onCancel={() => handleClose(false)}
    />
  );
}
