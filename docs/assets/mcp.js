'use strict';
for (const button of document.querySelectorAll('button[data-copy]')) {
  const source = document.getElementById(button.dataset.copy);
  if (!source || !navigator.clipboard) continue;
  const original = button.textContent;
  let timer;
  button.hidden = false;
  button.setAttribute('aria-live', 'polite');
  button.addEventListener('click', async () => {
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText(source.textContent);
      button.textContent = button.dataset.success;
    } catch {
      const selection = window.getSelection();
      if (selection) selection.selectAllChildren(source);
      button.textContent = button.dataset.failure;
    }
    timer = setTimeout(() => { button.textContent = original; }, 2400);
  });
}
