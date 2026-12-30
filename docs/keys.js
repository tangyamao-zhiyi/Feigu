const controls = document.querySelectorAll('.keylist button')
const halo = document.getElementById('indicator')
const tip = document.getElementById('key-tip')
const device = document.querySelector('.device')

function selectKey(control) {
  for (const other of controls) other.setAttribute('aria-pressed', String(other === control))
  halo.style.left = control.dataset.x + '%'
  halo.style.top = control.dataset.y + '%'
  halo.dataset.key = control.dataset.key
  tip.querySelector('strong').textContent = control.textContent
  tip.querySelector('span').textContent = control.dataset.tip
}

for (const control of controls) {
  control.addEventListener('click', () => selectKey(control))

  // The named buttons provide keyboard access to the same targets as the drawing.
  const hit = document.createElement('button')
  hit.type = 'button'
  hit.className = 'hit'
  hit.tabIndex = -1
  hit.dataset.key = control.dataset.key
  hit.style.left = control.dataset.x + '%'
  hit.style.top = control.dataset.y + '%'
  hit.setAttribute('aria-label', control.textContent)
  hit.setAttribute('aria-hidden', 'true')
  hit.addEventListener('click', () => selectKey(control))
  device.append(hit)
}
selectKey(document.querySelector('.keylist [aria-pressed=true]'))
