const express = require('express');
const controller = require('../controllers/aiController');
const { authenticateToken } = require('../middleware/authMiddleware');
const { authorizeRoles } = require('../middleware/roleMiddleware');
const { createRateLimiter } = require('../middleware/rateLimit');

const router = express.Router();
// Each call can reach a metered external API: cap per signed-in user.
const aiLimiter = createRateLimiter({ max: 30, keyGenerator: (req) => `ai:${req.user?.id || req.ip}` });

router.use(authenticateToken);
router.get('/status', controller.status);
router.post('/summarize', aiLimiter, controller.summarize);
router.post('/grade', authorizeRoles('ADMIN', 'TEACHER'), aiLimiter, controller.grade);

module.exports = router;
