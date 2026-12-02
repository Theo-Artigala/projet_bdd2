// Point d'entrée de la couche DAO : c'est ici qu'on choisit l'implémentation.
//   - PostgreSQL (par défaut) : dossier dao/pg/
//   - en mémoire (POD_DAO=memoire) : dossier dao/memoire/, sans base de données
// Les routes et les écrans ne savent pas laquelle est utilisée.
import { MemoireUtilisateurDao } from './memoire/MemoireUtilisateurDao';
import { MemoirePortefeuilleDao } from './memoire/MemoirePortefeuilleDao';
import { MemoireTokenDao } from './memoire/MemoireTokenDao';
import { MemoireCotationDao } from './memoire/MemoireCotationDao';
import { MemoirePositionDao } from './memoire/MemoirePositionDao';
import { MemoireOrdreDao } from './memoire/MemoireOrdreDao';
import { MemoireMouvementDao } from './memoire/MemoireMouvementDao';
import { MemoireStatsDao } from './memoire/MemoireStatsDao';
import { PgUtilisateurDao } from './pg/PgUtilisateurDao';
import { PgPortefeuilleDao } from './pg/PgPortefeuilleDao';
import { PgTokenDao } from './pg/PgTokenDao';
import { PgCotationDao } from './pg/PgCotationDao';
import { PgPositionDao } from './pg/PgPositionDao';
import { PgOrdreDao } from './pg/PgOrdreDao';
import { PgMouvementDao } from './pg/PgMouvementDao';
import { PgStatsDao } from './pg/PgStatsDao';
import { enTransaction } from './pg/connexion';

export const EN_MEMOIRE = process.env.POD_DAO === 'memoire';

/**
 * Exécute `fn` avec les DAO liés au contexte de l'utilisateur.
 * Avec PostgreSQL, tout se passe dans UNE transaction :
 *   BEGIN; SET LOCAL ROLE pod_<role>; set_config('app.user_id', id);
 *   ... fn(dao) ...
 *   COMMIT (ou ROLLBACK si une erreur est levée)
 *
 * @param {{role: 'joueur'|'admin'|'analyste'|'anonyme'|'moteur', utilisateurId?: number}} ctx
 * @param {(dao: object) => Promise<any>} fn
 */
export async function avecDaos(ctx, fn) {
  if (EN_MEMOIRE) {
    return fn({
      utilisateurs: new MemoireUtilisateurDao(ctx),
      portefeuilles: new MemoirePortefeuilleDao(ctx),
      tokens: new MemoireTokenDao(ctx),
      cotations: new MemoireCotationDao(ctx),
      positions: new MemoirePositionDao(ctx),
      ordres: new MemoireOrdreDao(ctx),
      mouvements: new MemoireMouvementDao(ctx),
      stats: new MemoireStatsDao(ctx),
    });
  }
  return enTransaction(ctx, (db) =>
    fn({
      utilisateurs: new PgUtilisateurDao(ctx, db),
      portefeuilles: new PgPortefeuilleDao(ctx, db),
      tokens: new PgTokenDao(ctx, db),
      cotations: new PgCotationDao(ctx, db),
      positions: new PgPositionDao(ctx, db),
      ordres: new PgOrdreDao(ctx, db),
      mouvements: new PgMouvementDao(ctx, db),
      stats: new PgStatsDao(ctx, db),
    })
  );
}
