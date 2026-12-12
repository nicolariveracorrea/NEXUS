-- NEXUS source system: ERP (PostgreSQL 16)
-- Runs once on first container start (fresh volume).

CREATE SCHEMA IF NOT EXISTS erp;

DROP TABLE IF EXISTS erp.order_lines, erp.orders, erp.products, erp.stores CASCADE;

CREATE TABLE erp.stores (
  store_id    integer      PRIMARY KEY,
  store_code  varchar(10)  NOT NULL UNIQUE,
  store_name  varchar(80)  NOT NULL,
  city        varchar(60)  NOT NULL,
  region      varchar(60)  NOT NULL,
  channel     varchar(20)  NOT NULL,
  created_at  timestamp(0) NOT NULL,
  updated_at  timestamp(0) NOT NULL
);

CREATE TABLE erp.products (
  product_id   integer       PRIMARY KEY,
  sku          varchar(20)   NOT NULL UNIQUE,
  product_name varchar(120)  NOT NULL,
  category     varchar(40)   NOT NULL,
  brand        varchar(60),
  unit_price   numeric(12,2) NOT NULL CHECK (unit_price >= 0),
  unit_cost    numeric(12,2) NOT NULL CHECK (unit_cost >= 0),
  is_active    boolean       NOT NULL DEFAULT true,
  created_at   timestamp(0)  NOT NULL,
  updated_at   timestamp(0)  NOT NULL
);

CREATE TABLE erp.orders (
  order_id        bigint        PRIMARY KEY,
  store_id        integer       NOT NULL REFERENCES erp.stores (store_id),
  customer_id     bigint        NOT NULL,
  order_ts        timestamp(0)  NOT NULL,
  status          varchar(20)   NOT NULL,
  currency        char(3)       NOT NULL DEFAULT 'CLP',
  gross_amount    numeric(14,2) NOT NULL,
  discount_amount numeric(14,2) NOT NULL DEFAULT 0,
  net_amount      numeric(14,2) NOT NULL,
  created_at      timestamp(0)  NOT NULL,
  updated_at      timestamp(0)  NOT NULL,
  CONSTRAINT ck_orders_status CHECK (status IN ('PAID', 'PENDING', 'CANCELLED'))
);

CREATE TABLE erp.order_lines (
  order_line_id   bigint        PRIMARY KEY,
  order_id        bigint        NOT NULL REFERENCES erp.orders (order_id),
  product_id      integer       NOT NULL REFERENCES erp.products (product_id),
  quantity        integer       NOT NULL CHECK (quantity > 0),
  unit_price      numeric(12,2) NOT NULL,
  discount_amount numeric(14,2) NOT NULL DEFAULT 0,
  line_net        numeric(14,2) NOT NULL,
  updated_at      timestamp(0)  NOT NULL
);

CREATE INDEX ix_orders_updated        ON erp.orders (updated_at);
CREATE INDEX ix_order_lines_updated   ON erp.order_lines (updated_at);
CREATE INDEX ix_products_updated      ON erp.products (updated_at);
CREATE INDEX ix_stores_updated        ON erp.stores (updated_at);
