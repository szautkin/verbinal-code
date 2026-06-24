// Greeting.jsx — JSX text with apostrophes and fragments was historically a
// rich source of flat-lexer false positives. JS family emits no diagnostics, so
// this must stay clean.
import { useState } from "react";

export default function Greeting({ name, count }) {
  const [open, setOpen] = useState(false);
  const label = open ? "Hide" : "Show";

  return (
    <section className="greeting">
      <h1>You've got {count} item(s), {name}!</h1>
      {count > 0 ? (
        <>
          <button onClick={() => setOpen((v) => !v)}>{label}</button>
          {open && <p>Don't forget to save — it's important {`(${count})`}.</p>}
        </>
      ) : (
        <p>Nothing here yet.</p>
      )}
    </section>
  );
}
