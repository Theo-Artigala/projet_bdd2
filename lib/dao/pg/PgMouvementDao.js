import { MouvementDao } from '../MouvementDao';
import { Mouvement } from '../../models/Mouvement';
import { lignes } from './outils';

export class PgMouvementDao extends MouvementDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  // La RLS ne laisse voir que les mouvements du portefeuille de l'utilisateur connecté
  async findMine(limite = 50) {
    const rows = await lignes(this.db, 'SELECT * FROM mouvement ORDER BY horodatage DESC, id DESC LIMIT $1', [limite]);
    return rows.map((r) => new Mouvement(r));
  }
}
