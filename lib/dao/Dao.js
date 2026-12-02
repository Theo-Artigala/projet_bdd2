// Classe de base de tous les DAO.
// Un DAO est créé POUR UNE REQUÊTE et connaît le contexte de l'utilisateur connecté :
//   ctx = { role: 'joueur' | 'admin' | 'analyste' | 'anonyme' | 'moteur', utilisateurId }
// Avec PostgreSQL (dao/pg/connexion.js), ce contexte se traduit par :
//   set_config('role', 'pod_<role>', true);  set_config('app.user_id', $1, true);
// et c'est la RLS qui filtrera les lignes.
export class Dao {
  constructor(ctx) {
    this.ctx = ctx;
  }

  nonImplemente(methode) {
    throw new Error(`${this.constructor.name}.${methode}() n'est pas implémenté`);
  }
}
