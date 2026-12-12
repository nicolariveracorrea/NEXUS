#!/usr/bin/env python3
"""NEXUS demo data generator.

Generates, with the standard library only and a deterministic seed:

  * docker/mysql/initdb/10_data.sql   (CRM source)
  * docker/postgres/initdb/10_data.sql (ERP source)
  * data/pos/sales_pos_YYYY-MM-DD.csv  (legacy POS feed, pipe delimited)
  * data/incremental/*.sql             (what-if batch for the incremental demo)

The generator never connects to a database. The SQL files are executed by the
MySQL/PostgreSQL containers on their first start (or manually by an operator).

Usage:
  python3 data/generator/generate.py                    # seed + POS + incremental
  python3 data/generator/generate.py --pos-only --pos-date 2026-12-12
  python3 data/generator/generate.py --incremental-only
"""

from __future__ import annotations

import argparse
import random
import sys
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

REGIONS: list[tuple[str, list[str]]] = [
    ("Metropolitana", ["Santiago", "Puente Alto", "Maipu", "La Florida",
                       "Nunoa", "Providencia", "Las Condes", "San Bernardo"]),
    ("Valparaiso", ["Valparaiso", "Vina del Mar", "Quilpue", "San Antonio",
                    "Los Andes", "La Calera", "Quillota", "Cartagena"]),
    ("Biobio", ["Concepcion", "Talcahuano", "Chillan", "Los Angeles",
                "Coronel", "Lota", "Penco", "Hualpen"]),
    ("Antofagasta", ["Antofagasta", "Calama", "Tocopilla", "Mejillones",
                     "Taltal", "Sierra Gorda", "Maria Elena", "Ollague"]),
    ("Araucania", ["Temuco", "Villarrica", "Padre Las Casas", "Angol",
                   "Victoria", "Lautaro", "Nueva Imperial", "Pucon"]),
]

FIRST_NAMES = [
    "Camila", "Sebastian", "Valentina", "Diego", "Antonia", "Matias",
    "Javiera", "Benjamin", "Florencia", "Vicente", "Catalina", "Martin",
    "Constanza", "Nicolas", "Isidora", "Felipe", "Josefa", "Ignacio",
    "Martina", "Cristobal", "Amanda", "Rodrigo", "Trinidad", "Andres",
    "Emilia", "Pablo", "Agustina", "Tomas", "Rocio", "Daniel",
]

LAST_NAMES = [
    "Gonzalez", "Munoz", "Rojas", "Diaz", "Perez", "Soto", "Contreras",
    "Silva", "Martinez", "Sepulveda", "Morales", "Rodriguez", "Lopez",
    "Fuentes", "Hernandez", "Torres", "Araya", "Flores", "Espinoza",
    "Valenzuela", "Castillo", "Tapia", "Reyes", "Gutierrez", "Castro",
    "Pizarro", "Alvarez", "Vasquez", "Sanchez", "Nunez",
]

SEGMENTS = ["RETAIL", "RETAIL", "RETAIL", "PYME", "PYME", "CORPORATIVO", "VIP"]

CATEGORY_SPECS = [
    ("Electrohogar", "ELE", ["LG", "Samsung", "Mademsa", "Electrolux"],
     (89990, 899990), ["Televisor", "Refrigerador", "Lavadora", "Microondas", "Aspiradora"]),
    ("Computacion", "COM", ["Lenovo", "HP", "Dell", "Asus"],
     (299990, 1899990), ["Notebook", "Monitor", "Desktop", "Tablet", "Impresora"]),
    ("Telefonia", "TEL", ["Samsung", "Xiaomi", "Motorola", "Apple"],
     (79990, 1299990), ["Smartphone", "Audifonos", "Smartwatch", "Cargador", "Parlante"]),
    ("Muebles", "MUE", ["Sodimac", "Muebles Andes", "Ikea"],
     (39990, 599990), ["Sofa", "Escritorio", "Silla", "Cama", "Comoda"]),
    ("Ropa", "ROP", ["Nike", "Adidas", "Levis", "Patagonia"],
     (9990, 129990), ["Polera", "Pantalon", "Zapatilla", "Chaqueta", "Poleron"]),
    ("Deportes", "DEP", ["Nike", "Adidas", "Wilson", "Spalding"],
     (7990, 299990), ["Pelota", "Mancuerna", "Bicicleta", "Raqueta", "Mochila"]),
    ("Alimentos", "ALI", ["Nestle", "Carozzi", "Coca Cola", "McCain"],
     (990, 29990), ["Cafe", "Arroz", "Bebida", "Galleta", "Congelado"]),
    ("Belleza", "BEL", ["Natura", "Avon", "Dove", "Loreal"],
     (2990, 89990), ["Crema", "Shampoo", "Perfume", "Jabon", "Protector"]),
]


@dataclass(frozen=True)
class Store:
    store_id: int
    store_code: str
    store_name: str
    city: str
    region: str
    channel: str
    created_at: datetime
    updated_at: datetime


@dataclass(frozen=True)
class Product:
    product_id: int
    sku: str
    product_name: str
    category: str
    brand: str
    unit_price: int
    unit_cost: int
    is_active: bool
    created_at: datetime
    updated_at: datetime


@dataclass(frozen=True)
class Customer:
    customer_id: int
    doc_type: str
    doc_number: str
    first_name: str
    last_name: str
    email: str | None
    phone: str | None
    city: str
    region: str
    segment: str
    created_at: datetime
    updated_at: datetime


@dataclass(frozen=True)
class OrderLine:
    order_line_id: int
    order_id: int
    product_id: int
    quantity: int
    unit_price: int
    discount_amount: int
    line_net: int
    updated_at: datetime


@dataclass(frozen=True)
class Order:
    order_id: int
    store_id: int
    customer_id: int
    order_ts: datetime
    status: str
    currency: str
    gross_amount: int
    discount_amount: int
    net_amount: int
    created_at: datetime
    updated_at: datetime


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
def sq(value: str | None) -> str:
    """SQL string literal (data is ASCII, so only quotes need escaping)."""
    if value is None:
        return "NULL"
    return "'" + value.replace("'", "''") + "'"


def ts(value: datetime) -> str:
    return value.strftime("%Y-%m-%d %H:%M:%S")


def money(value: float | int) -> str:
    return f"{value:.2f}"


def rut_dv(number: int) -> str:
    total, factor = 0, 2
    for digit in reversed(str(number)):
        total += int(digit) * factor
        factor = 2 if factor == 7 else factor + 1
    remainder = 11 - (total % 11)
    if remainder == 11:
        return "0"
    if remainder == 10:
        return "K"
    return str(remainder)


def chunked(rows: list[str], size: int = 200) -> list[list[str]]:
    return [rows[i:i + size] for i in range(0, len(rows), size)]


# ---------------------------------------------------------------------------
# Master data
# ---------------------------------------------------------------------------
def build_stores(anchor: date, seed: int) -> list[Store]:
    rng = random.Random(seed + 1)
    stores: list[Store] = []
    channels = ["RETAIL", "RETAIL", "RETAIL", "OUTLET", "EXPRESS"]
    for region_index, (region, cities) in enumerate(REGIONS):
        for offset, city in enumerate(cities):
            store_id = region_index * 8 + offset + 1
            created = datetime.combine(anchor - timedelta(days=rng.randint(400, 700)),
                                       time(rng.randint(8, 18), rng.randint(0, 59)))
            updated = created + timedelta(days=rng.randint(30, 240),
                                          minutes=rng.randint(0, 600))
            stores.append(Store(
                store_id=store_id,
                store_code=f"ST{store_id:03d}",
                store_name=f"Nexus {city} {offset + 1}",
                city=city,
                region=region,
                channel=channels[(store_id - 1) % len(channels)],
                created_at=created,
                updated_at=min(updated, datetime.combine(anchor - timedelta(days=5), time(20, 0))),
            ))
    return stores


def build_products(anchor: date, seed: int) -> list[Product]:
    rng = random.Random(seed + 2)
    products: list[Product] = []
    product_id = 0
    for category, prefix, brands, (price_lo, price_hi), descriptors in CATEGORY_SPECS:
        for index in range(100):
            product_id += 1
            brand = brands[index % len(brands)]
            descriptor = descriptors[index % len(descriptors)]
            model = 1000 + index * 7 + rng.randint(0, 6)
            price = int(round(rng.uniform(price_lo, price_hi), -1))
            cost = int(round(price * rng.uniform(0.55, 0.80), -1))
            created = datetime.combine(anchor - timedelta(days=rng.randint(90, 500)),
                                       time(rng.randint(8, 20), rng.randint(0, 59)))
            max_extra = max(1, (anchor - created.date()).days - 10)
            updated = created + timedelta(days=rng.randint(0, max_extra),
                                          minutes=rng.randint(0, 600))
            products.append(Product(
                product_id=product_id,
                sku=f"{prefix}-{product_id:04d}",
                product_name=f"{brand} {descriptor} {model}",
                category=category,
                brand=brand,
                unit_price=price,
                unit_cost=cost,
                is_active=(index % 29 != 0),
                created_at=created,
                updated_at=min(updated, datetime.combine(anchor - timedelta(days=3), time(20, 0))),
            ))
    return products


def build_customers(anchor: date, seed: int) -> list[Customer]:
    rng = random.Random(seed + 3)
    customers: list[Customer] = []
    rut_bases = rng.sample(range(8_000_000, 25_000_000), 2500)
    city_pairs = [(region, city) for region, cities in REGIONS for city in cities]
    domains = ["gmail.com", "outlook.com", "empresa.cl", "correo.cl", "yahoo.com"]

    for index, base in enumerate(rut_bases, start=1):
        first = FIRST_NAMES[rng.randrange(len(FIRST_NAMES))]
        last = LAST_NAMES[rng.randrange(len(LAST_NAMES))]
        region, city = city_pairs[rng.randrange(len(city_pairs))]
        slug = f"{first.lower()}.{last.lower()}.{index}"
        email: str | None
        if index % 211 == 0:
            email = None
        elif index % 173 == 0:
            email = f"{slug}.sin-arroba"
        elif index % 149 == 0:
            email = f"{slug}@@correo.cl"
        else:
            email = f"{slug}@{domains[index % len(domains)]}"

        segment = "" if index % 251 == 0 else SEGMENTS[rng.randrange(len(SEGMENTS))]
        created = datetime.combine(anchor - timedelta(days=rng.randint(90, 500)),
                                   time(rng.randint(7, 22), rng.randint(0, 59)))
        max_extra = max(0, (anchor - created.date()).days - 10)
        updated = created + timedelta(days=rng.randint(0, max_extra),
                                      minutes=rng.randint(0, 1440))
        customers.append(Customer(
            customer_id=index,
            doc_type="RUT",
            doc_number=f"{base}-{rut_dv(base)}",
            first_name=first,
            last_name=last,
            email=email,
            phone=None if index % 97 == 0 else f"+569{rng.randint(10_000_000, 99_999_999)}",
            city=city,
            region=region,
            segment=segment,
            created_at=created,
            updated_at=min(updated, datetime.combine(anchor - timedelta(days=5), time(21, 0))),
        ))
    return customers


def build_orders(anchor: date, seed: int, stores: list[Store],
                 products: list[Product], customers: list[Customer]) -> tuple[list[Order], list[OrderLine]]:
    rng = random.Random(seed + 4)
    active_products = [p for p in products if p.is_active]
    orders: list[Order] = []
    lines: list[OrderLine] = []
    line_id = 0
    statuses = ["PAID", "PENDING", "CANCELLED"]
    status_weights = [92, 6, 2]
    line_counts = [1, 2, 3, 4, 5, 6]
    line_weights = [14, 28, 25, 16, 11, 6]
    quantities = [1, 2, 3, 4, 5]
    quantity_weights = [55, 24, 10, 7, 4]
    discounts = [0.0, 0.0, 0.0, 0.0, 0.05, 0.10, 0.15]

    for order_id in range(1, 4001):
        order_day = anchor - timedelta(days=rng.randint(1, 60))
        order_ts = datetime.combine(order_day, time(rng.randint(8, 22), rng.randint(0, 59),
                                                   rng.randint(0, 59)))
        chosen = rng.sample(active_products, rng.choices(line_counts, line_weights)[0])
        gross_total = discount_total = net_total = 0
        latest_line_ts = order_ts
        for product in chosen:
            line_id += 1
            quantity = rng.choices(quantities, quantity_weights)[0]
            gross = product.unit_price * quantity
            discount = int(round(gross * rng.choice(discounts)))
            net = gross - discount
            updated = order_ts + timedelta(minutes=rng.randint(0, 180),
                                           seconds=rng.randint(0, 59))
            latest_line_ts = max(latest_line_ts, updated)
            lines.append(OrderLine(
                order_line_id=line_id,
                order_id=order_id,
                product_id=product.product_id,
                quantity=quantity,
                unit_price=product.unit_price,
                discount_amount=discount,
                line_net=net,
                updated_at=updated,
            ))
            gross_total += gross
            discount_total += discount
            net_total += net
        orders.append(Order(
            order_id=order_id,
            store_id=rng.choice(stores).store_id,
            customer_id=rng.choice(customers).customer_id,
            order_ts=order_ts,
            status=rng.choices(statuses, status_weights)[0],
            currency="CLP",
            gross_amount=gross_total,
            discount_amount=discount_total,
            net_amount=net_total,
            created_at=order_ts,
            updated_at=latest_line_ts + timedelta(minutes=rng.randint(0, 5)),
        ))
    return orders, lines


# ---------------------------------------------------------------------------
# SQL writers
# ---------------------------------------------------------------------------
def write_mysql_seed(path: Path, customers: list[Customer]) -> None:
    header = ("-- NEXUS CRM seed data. GENERATED by data/generator/generate.py.\n"
              "-- Do not edit by hand: change the generator and run it again.\n"
              "SET NAMES utf8mb4;\nUSE crm;\nDELETE FROM customers;\n\n")
    values = []
    for c in customers:
        values.append(
            "(" + ", ".join([
                str(c.customer_id), sq(c.doc_type), sq(c.doc_number), sq(c.first_name),
                sq(c.last_name), sq(c.email), sq(c.phone), sq(c.city), sq(c.region),
                sq(c.segment), sq(ts(c.created_at)), sq(ts(c.updated_at)),
            ]) + ")"
        )
    columns = ("INSERT INTO customers\n"
               "  (customer_id, doc_type, doc_number, first_name, last_name, email, phone,\n"
               "   city, region, segment, created_at, updated_at)\nVALUES\n")
    parts = [header]
    for chunk in chunked(values, 250):
        parts.append(columns + ",\n".join(chunk) + ";\n")
    path.write_text("".join(parts), encoding="utf-8")


def write_postgres_seed(path: Path, stores: list[Store], products: list[Product],
                        customers: list[Customer], orders: list[Order],
                        lines: list[OrderLine]) -> None:
    parts = [
        "-- NEXUS ERP seed data. GENERATED by data/generator/generate.py.\n",
        "-- Do not edit by hand: change the generator and run it again.\n\n",
        "SET client_encoding = 'UTF8';\n",
        "TRUNCATE erp.order_lines, erp.orders, erp.products, erp.stores CASCADE;\n\n",
    ]

    store_values = [
        "(" + ", ".join([
            str(s.store_id), sq(s.store_code), sq(s.store_name), sq(s.city),
            sq(s.region), sq(s.channel), sq(ts(s.created_at)), sq(ts(s.updated_at)),
        ]) + ")" for s in stores
    ]
    parts.append("INSERT INTO erp.stores\n"
                 "  (store_id, store_code, store_name, city, region, channel, created_at, updated_at)\nVALUES\n")
    parts.append(",\n".join(store_values) + ";\n\n")

    product_values = [
        "(" + ", ".join([
            str(p.product_id), sq(p.sku), sq(p.product_name), sq(p.category), sq(p.brand),
            money(p.unit_price), money(p.unit_cost), "true" if p.is_active else "false",
            sq(ts(p.created_at)), sq(ts(p.updated_at)),
        ]) + ")" for p in products
    ]
    for chunk in chunked(product_values, 200):
        parts.append("INSERT INTO erp.products\n"
                     "  (product_id, sku, product_name, category, brand, unit_price, unit_cost,\n"
                     "   is_active, created_at, updated_at)\nVALUES\n")
        parts.append(",\n".join(chunk) + ";\n\n")

    order_values = [
        "(" + ", ".join([
            str(o.order_id), str(o.store_id), str(o.customer_id), sq(ts(o.order_ts)),
            sq(o.status), sq(o.currency), money(o.gross_amount), money(o.discount_amount),
            money(o.net_amount), sq(ts(o.created_at)), sq(ts(o.updated_at)),
        ]) + ")" for o in orders
    ]
    for chunk in chunked(order_values, 250):
        parts.append("INSERT INTO erp.orders\n"
                     "  (order_id, store_id, customer_id, order_ts, status, currency,\n"
                     "   gross_amount, discount_amount, net_amount, created_at, updated_at)\nVALUES\n")
        parts.append(",\n".join(chunk) + ";\n\n")

    line_values = [
        "(" + ", ".join([
            str(l.order_line_id), str(l.order_id), str(l.product_id), str(l.quantity),
            money(l.unit_price), money(l.discount_amount), money(l.line_net),
            sq(ts(l.updated_at)),
        ]) + ")" for l in lines
    ]
    for chunk in chunked(line_values, 250):
        parts.append("INSERT INTO erp.order_lines\n"
                     "  (order_line_id, order_id, product_id, quantity, unit_price,\n"
                     "   discount_amount, line_net, updated_at)\nVALUES\n")
        parts.append(",\n".join(chunk) + ";\n\n")

    parts.append("COMMIT;\n")
    path.write_text("".join(parts), encoding="utf-8")


def write_incremental(crm_path: Path, erp_path: Path, customers: list[Customer],
                      products: list[Product]) -> None:
    rng = random.Random(42 + 5)
    chosen_customers = rng.sample(customers, 25)
    segments = ["VIP", "CORPORATIVO", "PYME", "RETAIL"]

    crm = ["-- Incremental CRM batch. GENERATED by data/generator/generate.py.",
           "-- Apply AFTER a full pipeline run: NOW() is intentionally newer than",
           "-- the watermark written by the full run.",
           "USE crm;", ""]
    for index, customer in enumerate(chosen_customers):
        email = f"{customer.first_name.lower()}.{customer.last_name.lower()}.{customer.customer_id}.upd@empresa.cl"
        phone = f"+569{20_000_000 + index * 137}"
        segment = segments[index % len(segments)]
        crm.append(
            "UPDATE customers\n"
            f"   SET email = {sq(email)},\n"
            f"       phone = {sq(phone)},\n"
            f"       segment = {sq(segment)},\n"
            "       updated_at = NOW()\n"
            f" WHERE customer_id = {customer.customer_id};\n"
        )
    crm_path.write_text("\n".join(crm), encoding="utf-8")

    chosen_products = rng.sample(products, 12)
    erp = ["-- Incremental ERP batch. GENERATED by data/generator/generate.py.",
           "-- New store/product/master data + 2 new paid orders. Keep the invariant",
           "-- order.updated_at >= max(order_line.updated_at) so incremental extracts",
           "-- never bring an orphan line without its header.",
           "BEGIN;", ""]
    for product in chosen_products:
        erp.append(
            "UPDATE erp.products\n"
            "   SET unit_price = GREATEST(ROUND(unit_price * 1.05), 100),\n"
            "       updated_at = NOW()\n"
            f" WHERE product_id = {product.product_id};\n"
        )
    erp.append(
        "UPDATE erp.stores\n"
        "   SET store_name = 'Nexus ST001 Renovada',\n"
        "       updated_at = NOW()\n"
        " WHERE store_id = 1;\n\n"
    )
    erp.append(
        "INSERT INTO erp.stores\n"
        "  (store_id, store_code, store_name, city, region, channel, created_at, updated_at)\n"
        "VALUES (41, 'ST041', 'Nexus Santiago 9', 'Santiago', 'Metropolitana',\n"
        "        'EXPRESS', NOW() - INTERVAL '60 days', NOW())\n"
        "ON CONFLICT (store_id) DO NOTHING;\n\n"
    )
    erp.append(
        "INSERT INTO erp.products\n"
        "  (product_id, sku, product_name, category, brand, unit_price, unit_cost,\n"
        "   is_active, created_at, updated_at)\n"
        "VALUES\n"
        "  (801, 'TEL-0801', 'Xiaomi Smartphone 14 Ultra', 'Telefonia', 'Xiaomi',\n"
        "   29990, 18000, true, NOW() - INTERVAL '30 days', NOW()),\n"
        "  (802, 'COM-0802', 'Lenovo Notebook IdeaPad 5', 'Computacion', 'Lenovo',\n"
        "   89990, 62000, true, NOW() - INTERVAL '30 days', NOW()),\n"
        "  (803, 'ELE-0803', 'Samsung Televisor 65 QLED', 'Electrohogar', 'Samsung',\n"
        "   149990, 98000, true, NOW() - INTERVAL '30 days', NOW())\n"
        "ON CONFLICT (product_id) DO NOTHING;\n\n"
    )
    erp.append(
        "INSERT INTO erp.orders\n"
        "  (order_id, store_id, customer_id, order_ts, status, currency, gross_amount,\n"
        "   discount_amount, net_amount, created_at, updated_at)\n"
        "VALUES\n"
        "  (9001, 41, 101, NOW() - INTERVAL '4 hours', 'PAID', 'CLP', 149970, 8999,\n"
        "   140971, NOW() - INTERVAL '4 hours', NOW()),\n"
        "  (9002, 1, 2500, NOW() - INTERVAL '2 hours', 'PAID', 'CLP', 239960, 14999,\n"
        "   224961, NOW() - INTERVAL '2 hours', NOW())\n"
        "ON CONFLICT (order_id) DO NOTHING;\n\n"
    )
    erp.append(
        "INSERT INTO erp.order_lines\n"
        "  (order_line_id, order_id, product_id, quantity, unit_price, discount_amount,\n"
        "   line_net, updated_at)\n"
        "VALUES\n"
        "  (900100, 9001, 801, 2, 29990, 0, 59980, NOW()),\n"
        "  (900101, 9001, 802, 1, 89990, 8999, 80991, NOW()),\n"
        "  (900200, 9002, 803, 1, 149990, 14999, 134991, NOW()),\n"
        "  (900201, 9002, 801, 3, 29990, 0, 89970, NOW())\n"
        "ON CONFLICT (order_line_id) DO NOTHING;\n\n"
    )
    erp.append("COMMIT;\n")
    erp_path.write_text("\n".join(erp), encoding="utf-8")


# ---------------------------------------------------------------------------
# POS writer
# ---------------------------------------------------------------------------
def write_pos_files(pos_dir: Path, anchor: date, days: int, seed: int,
                    stores: list[Store], products: list[Product],
                    only_date: date | None = None, reset: bool = False) -> int:
    pos_dir.mkdir(parents=True, exist_ok=True)
    if reset:
        for old in pos_dir.glob("sales_pos_*.csv"):
            old.unlink()
    active = [p for p in products if p.is_active]
    dates = [only_date] if only_date else [anchor - timedelta(days=offset)
                                          for offset in range(days - 1, -1, -1)]
    total_rows = 0
    for sale_date in dates:
        assert sale_date is not None
        rng = random.Random(f"{seed}:{sale_date.isoformat()}")
        rows: list[str] = []
        for store in stores:
            if rng.random() < 0.03:  # one store closed for maintenance
                continue
            row_count = rng.randint(50, 65)
            for product in rng.sample(active, row_count):
                quantity = rng.choices([1, 2, 3, 5, 8, 12, 20],
                                       [45, 25, 12, 8, 5, 3, 2])[0]
                gross = product.unit_price * quantity
                discount = int(round(gross * rng.choice([0.0, 0.0, 0.0, 0.05, 0.10])))
                net = gross - discount
                rows.append("|".join([
                    sale_date.isoformat(), store.store_code, product.sku,
                    str(quantity), money(gross), money(discount), money(net),
                    "CLP", str(rng.randint(1, 25)),
                ]))
        # Shuffle so downstream validation cannot rely on store ordering.
        rng.shuffle(rows)
        path = pos_dir / f"sales_pos_{sale_date.isoformat()}.csv"
        path.write_text("\n".join(rows) + "\n", encoding="utf-8")
        total_rows += len(rows)
        print(f"  POS {path.name}: {len(rows)} rows")
    return total_rows


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate NEXUS demo source data.")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--anchor", default=date.today().isoformat(),
                        help="last POS date, YYYY-MM-DD (default: today)")
    parser.add_argument("--pos-days", type=int, default=15,
                        help="number of daily POS files ending at --anchor")
    parser.add_argument("--pos-only", action="store_true",
                        help="only write POS files, do not touch SQL seeds")
    parser.add_argument("--pos-date", default=None,
                        help="write a single POS file for this date, YYYY-MM-DD")
    parser.add_argument("--incremental-only", action="store_true",
                        help="only rewrite data/incremental/*.sql")
    parser.add_argument("--reset-pos", action="store_true",
                        help="delete existing POS files before writing")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        anchor = date.fromisoformat(args.anchor)
        only_date = date.fromisoformat(args.pos_date) if args.pos_date else None
    except ValueError as exc:
        print(f"invalid date: {exc}", file=sys.stderr)
        return 2
    if args.pos_days < 1:
        print("--pos-days must be >= 1", file=sys.stderr)
        return 2

    print(f"NEXUS generator | seed={args.seed} anchor={anchor}")
    stores = build_stores(anchor, args.seed)
    products = build_products(anchor, args.seed)
    customers = build_customers(anchor, args.seed)

    if not args.incremental_only:
        pos_dir = ROOT / "data" / "pos"
        print("POS feed:")
        write_pos_files(pos_dir, anchor, args.pos_days, args.seed, stores, products,
                        only_date=only_date, reset=args.reset_pos)

    if args.pos_only:
        return 0

    if not args.incremental_only:
        orders, lines = build_orders(anchor, args.seed, stores, products, customers)
        mysql_path = ROOT / "docker" / "mysql" / "initdb" / "10_data.sql"
        pg_path = ROOT / "docker" / "postgres" / "initdb" / "10_data.sql"
        write_mysql_seed(mysql_path, customers)
        write_postgres_seed(pg_path, stores, products, customers, orders, lines)
        print(f"  {mysql_path.relative_to(ROOT)}: {len(customers)} customers")
        print(f"  {pg_path.relative_to(ROOT)}: {len(stores)} stores, {len(products)} products, "
              f"{len(orders)} orders, {len(lines)} lines")
        status_by_order = {o.order_id: o.status for o in orders}
        paid_lines = sum(1 for line in lines if status_by_order[line.order_id] == "PAID")
        paid_value = sum(line.line_net for line in lines if status_by_order[line.order_id] == "PAID")
        print(f"  expected fact: {paid_lines} ERP paid lines, {money(paid_value)} CLP net")

    inc_dir = ROOT / "data" / "incremental"
    inc_dir.mkdir(parents=True, exist_ok=True)
    write_incremental(inc_dir / "crm_updates.sql", inc_dir / "erp_updates.sql",
                      customers, products)
    print(f"  {inc_dir.relative_to(ROOT)}/crm_updates.sql, erp_updates.sql written")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
