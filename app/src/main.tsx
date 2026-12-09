import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import "./styles.css";
import { withoutBrowserMenu } from "./windows";

// The pop-out windows get the same from App.tsx, when they open
document.addEventListener("contextmenu", withoutBrowserMenu);

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);
