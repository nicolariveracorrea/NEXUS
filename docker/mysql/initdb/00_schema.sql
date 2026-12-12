-- NEXUS source system: CRM (MySQL 8.4)
-- Runs once on first container start (fresh volume).

CREATE DATABASE IF NOT EXISTS crm
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_0900_ai_ci;

USE crm;

DROP TABLE IF EXISTS customers;

CREATE TABLE customers (
  customer_id   BIGINT       NOT NULL,
  doc_type      VARCHAR(10)  NOT NULL,
  doc_number    VARCHAR(20)  NOT NULL,
  first_name    VARCHAR(60)  NOT NULL,
  last_name     VARCHAR(60)  NOT NULL,
  email         VARCHAR(120) NULL,
  phone         VARCHAR(30)  NULL,
  city          VARCHAR(60)  NOT NULL,
  region        VARCHAR(60)  NOT NULL,
  segment       VARCHAR(20)  NOT NULL DEFAULT 'RETAIL',
  created_at    DATETIME     NOT NULL,
  updated_at    DATETIME     NOT NULL,
  PRIMARY KEY (customer_id),
  UNIQUE KEY uk_customers_doc (doc_number),
  KEY ix_customers_updated (updated_at)
) ENGINE=InnoDB;
