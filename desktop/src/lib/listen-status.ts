export type ListenConn = "connecting" | "connected" | "reconnecting" | "offline";
export type ListenDotTone = "running" | "stopped" | "push" | "error";

export interface ListeningStatus {
  label: string;
  dotTone: ListenDotTone;
  tooltip: string;
}

/** Derive the listening status button label, dot color tone, and tooltip text. */
export function resolveListeningStatus(
  conn: ListenConn,
  listenServers: boolean,
  listenBinaries: boolean,
): ListeningStatus {
  switch (conn) {
    case "connecting":
      return {
        label: "Starting…",
        dotTone: "push",
        tooltip: "Starting the Rundock engine — click for engine details",
      };
    case "reconnecting":
      return {
        label: "Reconnecting…",
        dotTone: "push",
        tooltip: "Reconnecting to the Rundock engine — click for engine details",
      };
    case "offline":
      return {
        label: "Offline",
        dotTone: "error",
        tooltip: "The Rundock engine is offline — click for engine details",
      };
    case "connected":
    default: {
      if (listenServers && listenBinaries) {
        return {
          label: "Listening",
          dotTone: "running",
          tooltip: "Listening for servers and binary runs — click for engine details",
        };
      }
      if (listenServers) {
        return {
          label: "Listening",
          dotTone: "running",
          tooltip: "Listening for servers — click for engine details",
        };
      }
      if (listenBinaries) {
        return {
          label: "Listening",
          dotTone: "running",
          tooltip: "Listening for binary runs — click for engine details",
        };
      }
      return {
        label: "Not listening",
        dotTone: "stopped",
        tooltip: "Engine connected, auto-discovery listening is off — click for engine details",
      };
    }
  }
}
