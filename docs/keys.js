const controls = document.querySelectorAll('.choices button')
const halo = document.getElementById('indicator')
for (const control of controls) {
  control.addEventListener('click', () => {
    for (const other of controls) other.setAttribute('aria-pressed', String(other === control))
    halo.style.left = control.dataset.x + '%'
    halo.style.top = control.dataset.y + '%'
  })
}
