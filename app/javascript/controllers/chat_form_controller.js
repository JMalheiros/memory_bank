import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["textarea"]

  connect() {
    this.textareaTarget.addEventListener("keydown", this.onKeydown)
    this.textareaTarget.addEventListener("input", this.autosize)
  }

  disconnect() {
    this.textareaTarget.removeEventListener("keydown", this.onKeydown)
    this.textareaTarget.removeEventListener("input", this.autosize)
  }

  onKeydown = (event) => {
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault()
      this.element.requestSubmit()
    }
  }

  autosize = () => {
    const el = this.textareaTarget
    el.style.height = "auto"
    el.style.height = el.scrollHeight + "px"
  }
}
