(() => {
  const key = "drive-split-theme";
  const root = document.documentElement;

  function apply(choice) {
    if (choice === "dark" || choice === "light") root.dataset.theme = choice;
    else delete root.dataset.theme;
  }

  try {
    apply(localStorage.getItem(key));
  } catch {
    // System appearance works without storage.
  }

  document.addEventListener("DOMContentLoaded", () => {
    const picker = document.getElementById("appearance");
    const choice = root.dataset.theme || "system";
    picker.querySelector('input[value="' + choice + '"]').checked = true;
    picker.addEventListener("change", (event) => {
      const selected = event.target.value;
      apply(selected);
      try {
        if (selected === "system") localStorage.removeItem(key);
        else localStorage.setItem(key, selected);
      } catch {
        // Apply the choice for this visit when storage is unavailable.
      }
    });
    picker.hidden = false;
  });
})();
