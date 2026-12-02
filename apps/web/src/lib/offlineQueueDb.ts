/**
 * IndexedDB persistence for offline field interviews (`pesquisamaster_offline`).
 * Ensures collected interviews survive page reloads, crashes, and offline periods.
 */

const DB_NAME = "pesquisamaster_offline";
const DB_VERSION = 1;
const STORE_NAME = "interviews";

export interface OfflineInterviewRecord {
  readonly client_uuid: string;
  readonly createdAt: string;
  readonly duracao_segundos: number;
  readonly payload: Record<string, unknown>;
}

export function generateClientUuid(): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  return `pm-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
}

function openOfflineDb(): Promise<IDBDatabase | null> {
  if (typeof window === "undefined" || typeof window.indexedDB === "undefined") {
    return Promise.resolve(null);
  }
  return new Promise((resolve) => {
    try {
      const request = window.indexedDB.open(DB_NAME, DB_VERSION);
      request.onupgradeneeded = () => {
        const db = request.result;
        if (!db.objectStoreNames.contains(STORE_NAME)) {
          db.createObjectStore(STORE_NAME, { keyPath: "client_uuid" });
        }
      };
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => resolve(null);
    } catch {
      resolve(null);
    }
  });
}

export async function enqueueOfflineInterviewDb(
  payload: Record<string, unknown>,
  duracaoSegundos = 0,
  existingUuid?: string,
): Promise<OfflineInterviewRecord> {
  const clientUuid = existingUuid || generateClientUuid();
  const record: OfflineInterviewRecord = {
    client_uuid: clientUuid,
    createdAt: new Date().toISOString(),
    duracao_segundos: Math.max(0, Math.round(duracaoSegundos)),
    payload: {
      ...payload,
      client_uuid: clientUuid,
      duracao_segundos: Math.max(0, Math.round(duracaoSegundos)),
    },
  };

  const db = await openOfflineDb();
  if (!db) return record;

  await new Promise<void>((resolve) => {
    try {
      const tx = db.transaction(STORE_NAME, "readwrite");
      tx.objectStore(STORE_NAME).put(record);
      tx.oncomplete = () => resolve();
      tx.onerror = () => resolve();
    } catch {
      resolve();
    }
  });

  db.close();
  return record;
}

export async function getAllOfflineInterviewsDb(): Promise<OfflineInterviewRecord[]> {
  const db = await openOfflineDb();
  if (!db) return [];

  const records = await new Promise<OfflineInterviewRecord[]>((resolve) => {
    try {
      const tx = db.transaction(STORE_NAME, "readonly");
      const req = tx.objectStore(STORE_NAME).getAll();
      req.onsuccess = () => resolve((req.result as OfflineInterviewRecord[]) ?? []);
      req.onerror = () => resolve([]);
    } catch {
      resolve([]);
    }
  });

  db.close();
  return records;
}

export async function removeOfflineInterviewDb(clientUuid: string): Promise<void> {
  const db = await openOfflineDb();
  if (!db) return;

  await new Promise<void>((resolve) => {
    try {
      const tx = db.transaction(STORE_NAME, "readwrite");
      tx.objectStore(STORE_NAME).delete(clientUuid);
      tx.oncomplete = () => resolve();
      tx.onerror = () => resolve();
    } catch {
      resolve();
    }
  });

  db.close();
}
