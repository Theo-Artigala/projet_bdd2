import { CotationDao } from '../CotationDao';
import { Bougie } from '../../models/Cotation';
import { BusinessError } from '../../erreurs';
import { lignes, ligne } from './outils';

export class PgCotationDao extends CotationDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  async prixActuel(tokenId) {
    return (await ligne(this.db, 'SELECT prix_actuel($1) AS prix', [tokenId])).prix;
  }

  // Fonction SQL bougies() : la requête complexe (CTE, date_bin, agrégats ordonnés, jointure)
  async bougies(tokenId, intervalle = 5, limite = 300) {
    const rows = await lignes(
      this.db,
      `SELECT extract(epoch FROM debut)::bigint AS time,
              ouverture AS open, haut AS high, bas AS low, cloture AS close, volume
       FROM bougies($1, $2, $3)`,
      [tokenId, intervalle, limite]
    );
    if (!rows.length) throw new BusinessError('Token introuvable', 404);
    return rows.map((r) => new Bougie(r));
  }

  // Une seconde de marché : CALL de la procédure (seul le rôle moteur en a le droit)
  async genererCotations() {
    await this.db.query('CALL generer_cotations()');
  }
}
