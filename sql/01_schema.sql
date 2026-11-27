-- =====================================================================
-- PumpOrDump : création des tables (PostgreSQL)
-- On supprime tout puis on recrée : le script peut être rejoué de zéro.
-- =====================================================================

DROP TABLE IF EXISTS mouvement, ordre, position, cotation, token, portefeuille, utilisateur CASCADE;

-- ---------------------------------------------------------------------
-- UTILISATEUR : joueurs (humains ou bots), admins, analystes
-- ---------------------------------------------------------------------
CREATE TABLE utilisateur (
    id               SERIAL PRIMARY KEY,
    pseudo           TEXT NOT NULL CHECK (pseudo ~ '^[A-Za-z0-9_]{3,20}$'),
    role             TEXT NOT NULL DEFAULT 'joueur' CHECK (role IN ('joueur', 'admin', 'analyste')),
    bot              BOOLEAN NOT NULL DEFAULT false,
    date_inscription TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- un bot est forcément un joueur (bot => joueur)
    CHECK (NOT bot OR role = 'joueur')
);

-- Pseudo unique sans tenir compte des majuscules : « Alice » = « alice »
CREATE UNIQUE INDEX uq_utilisateur_pseudo ON utilisateur (lower(pseudo));

-- ---------------------------------------------------------------------
-- PORTEFEUILLE : un par joueur
-- ---------------------------------------------------------------------
CREATE TABLE portefeuille (
    id             SERIAL PRIMARY KEY,
    utilisateur_id INT NOT NULL UNIQUE REFERENCES utilisateur(id) ON DELETE CASCADE,
    solde          NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (solde >= 0)
);

-- ---------------------------------------------------------------------
-- TOKEN : actif fictif au prix aléatoire (actif, suspendu ou mort après un rug)
-- ---------------------------------------------------------------------
CREATE TABLE token (
    id            SERIAL PRIMARY KEY,
    nom           TEXT NOT NULL,
    symbole       TEXT NOT NULL UNIQUE,
    volatilite    NUMERIC(5,4) NOT NULL DEFAULT 0.02 CHECK (volatilite > 0 AND volatilite <= 1),
    prix_initial  NUMERIC(18,8) NOT NULL CHECK (prix_initial > 0),
    statut        TEXT NOT NULL DEFAULT 'actif' CHECK (statut IN ('actif', 'suspendu', 'mort')),
    date_creation TIMESTAMPTZ NOT NULL DEFAULT now(),
    date_mort     TIMESTAMPTZ,

    -- seul un token mort a une date de mort
    CHECK ((statut = 'mort') = (date_mort IS NOT NULL))
);

-- ---------------------------------------------------------------------
-- COTATION : un prix par token et par seconde
-- volume = montant échangé par le « reste du marché » (simulé)
-- ---------------------------------------------------------------------
CREATE TABLE cotation (
    id         SERIAL PRIMARY KEY,
    token_id   INT NOT NULL REFERENCES token(id) ON DELETE CASCADE,
    prix       NUMERIC(18,8) NOT NULL CHECK (prix > 0),
    volume     NUMERIC(16,2) NOT NULL DEFAULT 0 CHECK (volume >= 0),
    horodatage TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (token_id, horodatage)
);

-- Pour trouver vite le dernier prix d'un token
CREATE INDEX idx_cotation_token_date ON cotation (token_id, horodatage DESC);

-- ---------------------------------------------------------------------
-- POSITION : ce qu'un joueur détient sur un token (table d'association N-N)
-- quantite et cout = état courant, mis à jour par trigger à chaque ordre.
-- SL / TP : prix de déclenchement + % de la position vendu à ce moment.
-- ---------------------------------------------------------------------
CREATE TABLE position (
    id              SERIAL PRIMARY KEY,
    utilisateur_id  INT NOT NULL REFERENCES utilisateur(id),
    token_id        INT NOT NULL REFERENCES token(id),
    quantite        NUMERIC(30,12) NOT NULL DEFAULT 0 CHECK (quantite >= 0),
    cout            NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (cout >= 0),
    stop_loss       NUMERIC(18,8) CHECK (stop_loss > 0),
    stop_loss_pct   INT CHECK (stop_loss_pct BETWEEN 1 AND 100),
    take_profit     NUMERIC(18,8) CHECK (take_profit > 0),
    take_profit_pct INT CHECK (take_profit_pct BETWEEN 1 AND 100),
    statut          TEXT NOT NULL DEFAULT 'ouverte' CHECK (statut IN ('ouverte', 'fermee')),
    date_ouverture  TIMESTAMPTZ NOT NULL DEFAULT now(),
    date_fermeture  TIMESTAMPTZ,

    -- ouverte : pas de date de fermeture / fermée : date, plus de tokens, plus de stops
    CHECK (
        (statut = 'ouverte' AND date_fermeture IS NULL)
     OR (statut = 'fermee' AND date_fermeture IS NOT NULL AND quantite = 0
                           AND stop_loss IS NULL AND take_profit IS NULL)
    ),
    -- le stop loss est sous le take profit
    CHECK (stop_loss < take_profit),
    -- un SL / TP va toujours avec son pourcentage
    CHECK ((stop_loss IS NULL) = (stop_loss_pct IS NULL)),
    CHECK ((take_profit IS NULL) = (take_profit_pct IS NULL))
);

-- RG5 : une seule position OUVERTE par joueur et par token (index partiel)
CREATE UNIQUE INDEX uq_position_ouverte ON position (utilisateur_id, token_id) WHERE statut = 'ouverte';

CREATE INDEX idx_position_token ON position (token_id);

-- ---------------------------------------------------------------------
-- ORDRE : un achat ou une vente sur une position
-- cout_vendu (ventes) = part du coût de la position cédée, pour calculer le gain
-- ---------------------------------------------------------------------
CREATE TABLE ordre (
    id          SERIAL PRIMARY KEY,
    position_id INT NOT NULL REFERENCES position(id) ON DELETE CASCADE,
    sens        TEXT NOT NULL CHECK (sens IN ('achat', 'vente')),
    quantite    NUMERIC(30,12) NOT NULL CHECK (quantite > 0),
    prix        NUMERIC(18,8) NOT NULL CHECK (prix > 0),
    montant     NUMERIC(14,2) NOT NULL CHECK (montant >= 0),
    cout_vendu  NUMERIC(14,2) CHECK (cout_vendu >= 0),
    origine     TEXT NOT NULL DEFAULT 'manuel'
                CHECK (origine IN ('manuel', 'stop_loss', 'take_profit', 'rug')),
    horodatage  TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- seule une vente peut être automatique (SL, TP, rug)
    CHECK (sens = 'vente' OR origine = 'manuel'),
    -- cout_vendu existe pour une vente, et seulement pour une vente
    CHECK ((sens = 'vente') = (cout_vendu IS NOT NULL))
);

CREATE INDEX idx_ordre_position ON ordre (position_id, horodatage);

-- ---------------------------------------------------------------------
-- MOUVEMENT : journal des entrées / sorties d'argent du portefeuille
-- achat = débit, vente = crédit, bonus = 1 000 $ offerts à l'inscription
-- ---------------------------------------------------------------------
CREATE TABLE mouvement (
    id              SERIAL PRIMARY KEY,
    portefeuille_id INT NOT NULL REFERENCES portefeuille(id) ON DELETE CASCADE,
    ordre_id        INT UNIQUE REFERENCES ordre(id),
    montant         NUMERIC(14,2) NOT NULL,
    type            TEXT NOT NULL CHECK (type IN ('achat', 'vente', 'bonus')),
    horodatage      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CHECK (
        (type = 'achat' AND montant < 0 AND ordre_id IS NOT NULL)
     OR (type = 'vente' AND montant > 0 AND ordre_id IS NOT NULL)
     OR (type = 'bonus' AND montant > 0 AND ordre_id IS NULL)
    )
);

CREATE INDEX idx_mouvement_portefeuille ON mouvement (portefeuille_id);
