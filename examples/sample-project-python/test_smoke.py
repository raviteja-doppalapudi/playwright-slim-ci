from playwright.sync_api import Page, expect


def test_fill_form(page: Page) -> None:
    page.set_content(
        '<form onsubmit="event.preventDefault(); out.textContent = \'Hello, \' + name.value">'
        '<label>Name <input id="name"></label><button>Greet</button></form><p id="out"></p>'
    )
    page.get_by_label("Name").fill("CI")
    page.get_by_role("button", name="Greet").click()
    expect(page.locator("#out")).to_have_text("Hello, CI")
