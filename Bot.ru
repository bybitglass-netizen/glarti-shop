import asyncio
import html
import json
import logging
import os
from collections import defaultdict
from datetime import datetime

from aiogram import Bot, Dispatcher, F
from aiogram.exceptions import TelegramBadRequest
from aiogram.filters import Command, CommandStart
from aiogram.types import (
    CallbackQuery,
    InlineKeyboardButton,
    InlineKeyboardMarkup,
    KeyboardButton,
    Message,
    ReplyKeyboardMarkup,
    WebAppInfo,
)

# ---------- НАСТРОЙКИ (берутся из переменных окружения хостинга) ----------
BOT_TOKEN = os.getenv("BOT_TOKEN", "").strip()
WEBAPP_URL = os.getenv("WEBAPP_URL", "https://index-v2-hazel.vercel.app").strip()
_raw_admin_id = os.getenv("ADMIN_ID", "0").strip()
ADMIN_ID = int(_raw_admin_id) if _raw_admin_id.isdigit() else 0

STAR_PRICE_RUB = 1.60
MIN_STARS = 50
STAR_PRESETS = [100, 500, 1000, 2500]

METHODS = {
    "rub": "СБП / Карта",
    "ton": "TON (Tonkeeper)",
}

PREMIUM_PLANS = {
    "3m": ("3 месяца", 1290),
    "6m": ("6 месяцев (−15%)", 1790),
    "12m": ("12 месяцев (Хит)", 3190),
}

# Текст приветствия после нажатия «Старт» (/start) — меняйте прямо здесь
WELCOME_TEXT = (
    "Привет! Это <b>glarti shop</b>.\n\n"
    f"Курс звёзд: <b>{STAR_PRICE_RUB:.2f} ₽ / ★</b> (от {MIN_STARS} ★).\n\n"
    "Управляйте магазином кнопками ниже или командами:\n"
    "• /stars 500 — расчёт и заказ звёзд\n"
    "• /premium — тарифы Telegram Premium\n"
    "• /help — справка"
)

# Временная история заказов в памяти (обнуляется при перезапуске сервера)
USER_ORDERS: dict[int, list[str]] = defaultdict(list)
ORDER_COUNTER = 1000

dp = Dispatcher()


def next_order_id() -> int:
    global ORDER_COUNTER
    ORDER_COUNTER += 1
    return ORDER_COUNTER


def fmt_rub(value: int) -> str:
    return f"{value:,}".replace(",", " ")


def calc_rub(amount: int) -> int:
    return round(amount * STAR_PRICE_RUB)


def format_buyer(user) -> str:
    if user.username:
        return f"@{html.escape(user.username)} (id: <code>{user.id}</code>)"
    return f"{html.escape(user.full_name)} (id: <code>{user.id}</code>)"


async def notify_admin(bot: Bot, text: str) -> None:
    if not ADMIN_ID:
        logging.warning("ADMIN_ID не задан — уведомление админу пропущено.")
        return
    try:
        await bot.send_message(ADMIN_ID, text, parse_mode="HTML")
    except Exception:
        logging.exception("Не удалось отправить уведомление админу (id=%s)", ADMIN_ID)


# ---------- КЛАВИАТУРЫ ----------
def main_menu_kb() -> ReplyKeyboardMarkup:
    return ReplyKeyboardMarkup(
        keyboard=[
            [KeyboardButton(text="Открыть glarti shop", web_app=WebAppInfo(url=WEBAPP_URL))],
            [KeyboardButton(text="⭐ Купить звёзды"), KeyboardButton(text="💜 Premium")],
            [KeyboardButton(text="🧾 Мои заказы"), KeyboardButton(text="❓ Помощь")],
        ],
        resize_keyboard=True,
    )


def stars_kb(amount: int = 500, method: str = "rub") -> InlineKeyboardMarkup:
    rub = calc_rub(amount)
    preset_row = [
        InlineKeyboardButton(
            text=("• " if p == amount else "") + f"{p} ★",
            callback_data=f"st_set:{p}:{method}",
        )
        for p in STAR_PRESETS
    ]
    method_row = [
        InlineKeyboardButton(
            text=("✅ " if key == method else "") + ("СБП / Карта" if key == "rub" else "TON"),
            callback_data=f"st_set:{amount}:{key}",
        )
        for key in ("rub", "ton")
    ]
    confirm_row = [
        InlineKeyboardButton(
            text=f"Оформить {amount} ★ — {fmt_rub(rub)} ₽",
            callback_data=f"st_buy:{amount}:{method}",
        )
    ]
    return InlineKeyboardMarkup(inline_keyboard=[preset_row, method_row, confirm_row])


def premium_kb() -> InlineKeyboardMarkup:
    rows = [
        [
            InlineKeyboardButton(
                text=f"{title} — {fmt_rub(price)} ₽",
                callback_data=f"pr_buy:{plan_id}",
            )
        ]
        for plan_id, (title, price) in PREMIUM_PLANS.items()
    ]
    return InlineKeyboardMarkup(inline_keyboard=rows)


async def render_stars_message(
    target: Message, amount: int = 500, method: str = "rub", edit: bool = False
) -> None:
    rub = calc_rub(amount)
    text = (
        "<b>Покупка Telegram Stars</b>\n"
        f"Пакет: <b>{amount} ★</b>\n"
        f"Курс: {STAR_PRICE_RUB:.2f} ₽ / ★\n"
        f"Оплата: <b>{METHODS[method]}</b>\n"
        f"Итого: <b>{fmt_rub(rub)} ₽</b>\n\n"
        "<i>Своё количество можно ввести командой, например: /stars 750</i>"
    )
    markup = stars_kb(amount=amount, method=method)
    if edit:
        try:
            await target.edit_text(text, reply_markup=markup, parse_mode="HTML")
        except TelegramBadRequest as exc:
            if "message is not modified" not in str(exc).lower():
                raise
    else:
        await target.answer(text, reply_markup=markup, parse_mode="HTML")


# ---------- КОМАНДЫ И КНОПКИ МЕНЮ ----------
@dp.message(CommandStart())
async def cmd_start(message: Message) -> None:
    await message.answer(WELCOME_TEXT, reply_markup=main_menu_kb(), parse_mode="HTML")


@dp.message(Command("help"))
@dp.message(F.text == "❓ Помощь")
async def cmd_help(message: Message) -> None:
    await message.answer(
        "<b>Как оформить заказ:</b>\n"
        "1. Нажмите <b>Открыть glarti shop</b> или <b>⭐ Купить звёзды</b>.\n"
        "2. Выберите пакет (или введите <code>/stars 750</code>) и способ оплаты.\n"
        "3. Нажмите <b>Оформить</b> — заявка сразу уйдёт менеджеру на выдачу.",
        reply_markup=main_menu_kb(),
        parse_mode="HTML",
    )


@dp.message(Command("stars"))
@dp.message(F.text == "⭐ Купить звёзды")
async def cmd_stars(message: Message) -> None:
    parts = (message.text or "").split()
    amount = 500
    if len(parts) > 1 and parts[0].startswith("/stars"):
        if parts[1].isdigit():
            amount = max(MIN_STARS, int(parts[1]))
        else:
            await message.answer(
                f"Укажите целое число от {MIN_STARS}, например: <code>/stars 500</code>",
                parse_mode="HTML",
            )
            return
    await render_stars_message(message, amount=amount, method="rub", edit=False)


@dp.message(Command("premium"))
@dp.message(F.text == "💜 Premium")
async def cmd_premium(message: Message) -> None:
    await message.answer(
        "<b>Выберите тариф Telegram Premium:</b>",
        reply_markup=premium_kb(),
        parse_mode="HTML",
    )


@dp.message(F.text == "🧾 Мои заказы")
async def cmd_orders(message: Message) -> None:
    orders = USER_ORDERS.get(message.from_user.id, [])
    if not orders:
        await message.answer(
            "У вас пока нет оформленных заявок в этой сессии.\n"
            "Нажмите <b>⭐ Купить звёзды</b> или откройте <b>glarti shop</b>.",
            reply_markup=main_menu_kb(),
            parse_mode="HTML",
        )
        return
    last_orders = "\n".join(reversed(orders[-10:]))
    await message.answer(
        f"<b>Ваши последние заявки:</b>\n\n{last_orders}",
        reply_markup=main_menu_kb(),
        parse_mode="HTML",
    )


# ---------- ОБРАБОТЧИКИ INLINE-КНОПОК ----------
@dp.callback_query(F.data.startswith("st_set:"))
async def on_stars_set(callback: CallbackQuery) -> None:
    parts = callback.data.split(":")
    if len(parts) != 3 or not parts[1].isdigit() or parts[2] not in METHODS:
        await callback.answer("Некорректные данные кнопки", show_alert=True)
        return
    amount = max(MIN_STARS, int(parts[1]))
    method = parts[2]
    if isinstance(callback.message, Message):
        await render_stars_message(callback.message, amount=amount, method=method, edit=True)
    await callback.answer()


@dp.callback_query(F.data.startswith("st_buy:"))
async def on_stars_buy(callback: CallbackQuery, bot: Bot) -> None:
    parts = callback.data.split(":")
    if len(parts) != 3 or not parts[1].isdigit() or parts[2] not in METHODS:
        await callback.answer("Некорректные данные заказа", show_alert=True)
        return

    amount = max(MIN_STARS, int(parts[1]))
    method = parts[2]
    rub = calc_rub(amount)
    order_id = next_order_id()
    stamp = datetime.now().strftime("%d.%m %H:%M")

    USER_ORDERS[callback.from_user.id].append(
        f"#{order_id} ({stamp}) — {amount} ★ · {fmt_rub(rub)} ₽ · {METHODS[method]}"
    )

    if isinstance(callback.message, Message):
        await callback.message.answer(
            f"Заявка <b>#{order_id}</b> создана!\n"
            f"Товар: <b>{amount} ★</b>\n"
            f"Сумма: <b>{fmt_rub(rub)} ₽</b>\n"
            f"Оплата: <b>{METHODS[method]}</b>\n\n"
            "Ожидайте реквизиты или подтверждение от менеджера.",
            parse_mode="HTML",
        )

    await notify_admin(
        bot,
        f"<b>Новый заказ звёзд #{order_id}</b>\n"
        f"Покупатель: {format_buyer(callback.from_user)}\n"
        f"Товар: {amount} ★\n"
        f"Сумма: {fmt_rub(rub)} ₽\n"
        f"Способ: {METHODS[method]}",
    )
    await callback.answer(f"Заявка #{order_id} отправлена")


@dp.callback_query(F.data.startswith("pr_buy:"))
async def on_premium_buy(callback: CallbackQuery, bot: Bot) -> None:
    plan_id = callback.data.split(":", 1)[1]
    if plan_id not in PREMIUM_PLANS:
        await callback.answer("Тариф не найден", show_alert=True)
        return

    title, price = PREMIUM_PLANS[plan_id]
    order_id = next_order_id()
    stamp = datetime.now().strftime("%d.%m %H:%M")

    USER_ORDERS[callback.from_user.id].append(
        f"#{order_id} ({stamp}) — Premium {title} · {fmt_rub(price)} ₽"
    )

    if isinstance(callback.message, Message):
        await callback.message.answer(
            f"Заявка <b>#{order_id}</b> создана!\n"
            f"Товар: <b>Telegram Premium ({title})</b>\n"
            f"Сумма: <b>{fmt_rub(price)} ₽</b>\n\n"
            "Ожидайте реквизиты или подтверждение от менеджера.",
            parse_mode="HTML",
        )

    await notify_admin(
        bot,
        f"<b>Новый заказ Premium #{order_id}</b>\n"
        f"Покупатель: {format_buyer(callback.from_user)}\n"
        f"Тариф: {title}\n"
        f"Сумма: {fmt_rub(price)} ₽",
    )
    await callback.answer(f"Заявка #{order_id} отправлена")


# ---------- ЗАКАЗЫ ИЗ MINI APP (tg.sendData) ----------
@dp.message(F.web_app_data)
async def on_webapp_order(message: Message, bot: Bot) -> None:
    raw = message.web_app_data.data
    order_id = next_order_id()
    stamp = datetime.now().strftime("%d.%m %H:%M")

    try:
        order = json.loads(raw)
        title = html.escape(str(order.get("title", "Не указано")))
        recipient = html.escape(str(order.get("username", "Не указан")))
        rub_val = html.escape(str(order.get("rub", "—")))
        method = html.escape(str(order.get("method", "Не указан")))
        summary = (
            f"<b>Заказ из glarti shop #{order_id}</b>\n"
            f"Товар: {title}\n"
            f"Получатель: {recipient}\n"
            f"Сумма: {rub_val} ₽\n"
            f"Оплата: {method}"
        )
        short_line = f"#{order_id} ({stamp}) — {title} · {rub_val} ₽ · {method}"
    except Exception:
        summary = f"<b>Заявка из Mini App #{order_id}</b>\n<code>{html.escape(raw)}</code>"
        short_line = f"#{order_id} ({stamp}) — Mini App"

    USER_ORDERS[message.from_user.id].append(short_line)
    await message.answer(
        f"{summary}\n\nОжидайте реквизиты или подтверждение от менеджера.",
        parse_mode="HTML",
    )
    await notify_admin(bot, f"От: {format_buyer(message.from_user)}\n{summary}")


async def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s | %(levelname)s | %(message)s",
    )
    if not BOT_TOKEN:
        raise RuntimeError("Не задана переменная окружения BOT_TOKEN")

    bot = Bot(token=BOT_TOKEN)
    await bot.delete_webhook(drop_pending_updates=True)
    logging.info("Бот запущен. WEBAPP_URL=%s, ADMIN_ID=%s", WEBAPP_URL, ADMIN_ID)
    await dp.start_polling(bot)


if __name__ == "__main__":
    asyncio.run(main())
