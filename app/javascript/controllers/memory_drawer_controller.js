import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["drawer", "form", "typeField", "slugField", "descField", "bodyField"]
  static values  = { baseUrl: { type: String, default: "/v1/memories" } }

  open(event) {
    const el = event.currentTarget
    this.fill({
      type: el.dataset.type,
      slug: el.dataset.slug,
      description: el.dataset.description,
      body: el.dataset.body,
      editing: true,
    })
  }

  openNew(event) {
    this.fill({
      type: event.currentTarget.dataset.type,
      slug: "",
      description: "",
      body: "",
      editing: false,
    })
  }

  close() {
    this.drawerTarget.hidden = true
  }

  deleteEntry() {
    if (!this.slugFieldTarget.value) return
    const url = `${this.baseUrlValue}/${this.typeFieldTarget.value}/${this.slugFieldTarget.value}`
    fetch(url, {
      method: "DELETE",
      headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]").content,
                 Accept: "text/vnd.turbo-stream.html" },
    }).then(r => r.text()).then(Turbo.renderStreamMessage)
    this.close()
  }

  fill({ type, slug, description, body, editing }) {
    this.typeFieldTarget.value = type
    this.slugFieldTarget.value = slug
    this.slugFieldTarget.readOnly = editing
    this.descFieldTarget.value = description
    this.bodyFieldTarget.value = body
    if (editing) {
      this.formTarget.action = `${this.baseUrlValue}/${type}/${slug}`
      this.formTarget.querySelector('input[name=_method]')?.remove()
      const methodInput = document.createElement("input")
      methodInput.type = "hidden"; methodInput.name = "_method"; methodInput.value = "patch"
      this.formTarget.prepend(methodInput)
    } else {
      this.formTarget.action = this.baseUrlValue
      this.formTarget.querySelector('input[name=_method]')?.remove()
    }
    this.drawerTarget.hidden = false
  }
}
